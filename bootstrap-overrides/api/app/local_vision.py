"""Deterministic, local-only image analysis for electrical drawing review.

This module produces geometric/OCR candidates and visual overlays. It deliberately
never emits verified EPLAN symbols or electrical connections: those require review
and a separately validated engineering model.
"""
from __future__ import annotations

import hashlib
import math
import os
import re
import shutil
from pathlib import Path
from typing import Any

import cv2
import numpy as np
from PIL import Image, ImageOps


MAX_ANALYSIS_DIMENSION = 4000
MIN_ANALYSIS_DIMENSION = 640
MAX_LINE_CANDIDATES = 600
MAX_JUNCTION_CANDIDATES = 400
MAX_REGION_CANDIDATES = 200
MAX_TEXT_CANDIDATES = 800


def _normal_angle(dx: float, dy: float) -> float:
    angle = math.degrees(math.atan2(dy, dx))
    while angle > 90.0:
        angle -= 180.0
    while angle < -90.0:
        angle += 180.0
    return angle


def _detect_page_orientation(gray: np.ndarray) -> dict[str, Any]:
    """Estimate a right-angle correction from the location of the drawing title/grid band.

    This is deliberately conservative. It reports uncertainty when two edges have
    similar grid density; it never relies on OCR and never changes the source image.
    """
    if gray is None or gray.ndim != 2 or gray.size == 0:
        return {
            "status": "uncertain", "recommendedRotationDeg": 0,
            "bestEdge": None, "scoreByEdge": {},
            "dominanceRatio": 0.0, "overallGridDensity": 0.0,
            "message": "Orientation could not be estimated from an empty image.",
        }

    height, width = gray.shape
    scale = min(1.0, 1000.0 / float(max(height, width)))
    if scale < 1.0:
        work = cv2.resize(
            gray,
            (max(1, int(round(width * scale))), max(1, int(round(height * scale)))),
            interpolation=cv2.INTER_AREA,
        )
    else:
        work = gray.copy()

    work = cv2.GaussianBlur(work, (3, 3), 0)
    _threshold_value, binary = cv2.threshold(
        work, 0, 255, cv2.THRESH_BINARY_INV | cv2.THRESH_OTSU
    )
    work_height, work_width = binary.shape
    horizontal_kernel = max(16, work_width // 20)
    vertical_kernel = max(16, work_height // 20)
    horizontal = cv2.morphologyEx(
        binary,
        cv2.MORPH_OPEN,
        cv2.getStructuringElement(cv2.MORPH_RECT, (horizontal_kernel, 1)),
    )
    vertical = cv2.morphologyEx(
        binary,
        cv2.MORPH_OPEN,
        cv2.getStructuringElement(cv2.MORPH_RECT, (1, vertical_kernel)),
    )
    grid = cv2.bitwise_or(horizontal, vertical)

    band = max(10, int(round(min(work_height, work_width) * 0.22)))
    score_by_edge = {
        "top": float(np.count_nonzero(grid[:band, :]) / float(band * work_width)),
        "bottom": float(np.count_nonzero(grid[work_height - band:, :]) / float(band * work_width)),
        "left": float(np.count_nonzero(grid[:, :band]) / float(work_height * band)),
        "right": float(np.count_nonzero(grid[:, work_width - band:]) / float(work_height * band)),
    }
    ranked = sorted(score_by_edge.items(), key=lambda item: item[1], reverse=True)
    best_edge, best_score = ranked[0]
    second_edge, second_score = ranked[1]
    dominance = best_score / max(second_score, 1e-6)
    overall_density = float(np.count_nonzero(grid) / float(work_height * work_width))

    # A title block/grid band is normally much denser than the adjacent page edge.
    # This ratio protects portrait parameter tables such as page 2, where left and
    # bottom edge scores are close and a forced rotation would be unsafe.
    confident = best_score >= 0.08 and dominance >= 1.25 and (best_score - second_score) >= 0.035
    rotation_by_edge = {"bottom": 0, "top": 180, "left": 90, "right": -90}
    recommended = rotation_by_edge[best_edge] if confident else 0
    return {
        "status": "confident" if confident else "uncertain",
        "recommendedRotationDeg": recommended,
        "bestEdge": best_edge,
        "scoreByEdge": {key: round(value, 4) for key, value in score_by_edge.items()},
        "bestScore": round(best_score, 4),
        "secondBestEdge": second_edge,
        "secondBestScore": round(second_score, 4),
        "dominanceRatio": round(dominance, 3),
        "overallGridDensity": round(overall_density, 4),
        "message": (
            "A single page-grid/title-block edge dominates; the suggested right-angle correction is applied to the analysis copy only."
            if confident else
            "No page edge dominates with sufficient margin. The source orientation is preserved and manual review is required."
        ),
    }


def _map_point_to_source(
    x: float,
    y: float,
    rotation_deg: int,
    source_width: int,
    source_height: int,
    scale: float,
) -> tuple[float, float]:
    """Map a point from the resized, rotated analysis image back to source pixels."""
    rx = float(x) / scale
    ry = float(y) / scale
    if rotation_deg == 180:
        return source_width - 1.0 - rx, source_height - 1.0 - ry
    if rotation_deg == 90:
        return source_width - 1.0 - ry, rx
    if rotation_deg == -90:
        return ry, source_height - 1.0 - rx
    return rx, ry


def _map_box_to_source(
    x: float,
    y: float,
    width: float,
    height: float,
    rotation_deg: int,
    source_width: int,
    source_height: int,
    scale: float,
) -> tuple[float, float, float, float]:
    points = [
        _map_point_to_source(x, y, rotation_deg, source_width, source_height, scale),
        _map_point_to_source(x + width, y, rotation_deg, source_width, source_height, scale),
        _map_point_to_source(x, y + height, rotation_deg, source_width, source_height, scale),
        _map_point_to_source(x + width, y + height, rotation_deg, source_width, source_height, scale),
    ]
    xs = [point[0] for point in points]
    ys = [point[1] for point in points]
    left, top = min(xs), min(ys)
    right, bottom = max(xs), max(ys)
    return left, top, max(0.0, right - left), max(0.0, bottom - top)


def _map_text_items_to_source(
    text_report: dict[str, Any],
    rotation_deg: int,
    source_width: int,
    source_height: int,
) -> None:
    for item in text_report.get("items", []):
        x, y, width, height = _map_box_to_source(
            item.get("xPx", 0.0), item.get("yPx", 0.0),
            item.get("widthPx", 0.0), item.get("heightPx", 0.0),
            rotation_deg, source_width, source_height, 1.0,
        )
        item["xPx"] = round(x, 2)
        item["yPx"] = round(y, 2)
        item["widthPx"] = round(width, 2)
        item["heightPx"] = round(height, 2)


def _resolve_tesseract() -> str | None:
    configured = os.environ.get("TESSERACT_CMD", "").strip()
    candidates = [configured] if configured else []
    located = shutil.which("tesseract")
    if located:
        candidates.append(located)
    if os.name == "nt":
        candidates.extend([
            r"C:\Program Files\Tesseract-OCR\tesseract.exe",
            r"C:\Program Files (x86)\Tesseract-OCR\tesseract.exe",
        ])
    for candidate in candidates:
        if candidate and Path(candidate).is_file():
            return str(Path(candidate))
    return None


def _detect_text(gray: np.ndarray, scale: float, enabled: bool, language: str) -> dict[str, Any]:
    if not enabled:
        return {"status": "disabled", "engine": None, "items": [], "message": "OCR was disabled for this analysis."}

    try:
        import pytesseract
        from pytesseract import Output
    except Exception:
        return {
            "status": "package_missing", "engine": "Tesseract OCR",
            "items": [], "message": "Install the local Python package pytesseract to enable OCR.",
        }

    executable = _resolve_tesseract()
    if not executable:
        return {
            "status": "engine_missing", "engine": "Tesseract OCR",
            "items": [], "message": "Install the local Tesseract executable or set TESSERACT_CMD. No cloud OCR was used.",
        }

    pytesseract.pytesseract.tesseract_cmd = executable
    try:
        data = pytesseract.image_to_data(
            Image.fromarray(gray),
            lang=language,
            config="--psm 11",
            output_type=Output.DICT,
            timeout=30,
        )
        items: list[dict[str, Any]] = []
        count = len(data.get("text", []))
        for index in range(count):
            value = str(data["text"][index]).strip()
            try:
                confidence = float(data["conf"][index])
            except (TypeError, ValueError):
                confidence = -1.0
            if not value or confidence < 0:
                continue
            x = int(data["left"][index])
            y = int(data["top"][index])
            width = int(data["width"][index])
            height = int(data["height"][index])
            items.append({
                "text": value[:255],
                "confidence": round(max(0.0, min(1.0, confidence / 100.0)), 3),
                "xPx": round(x / scale, 2),
                "yPx": round(y / scale, 2),
                "widthPx": round(width / scale, 2),
                "heightPx": round(height / scale, 2),
                "verified": False,
            })
            if len(items) >= MAX_TEXT_CANDIDATES:
                break
        return {
            "status": "completed", "engine": "Tesseract OCR",
            "language": language, "items": items,
            "message": "OCR text is candidate data only and has not been verified.",
        }
    except Exception as exc:
        return {
            "status": "failed", "engine": "Tesseract OCR", "items": [],
            "message": "Local OCR failed: " + str(exc)[:500],
        }


def analyze_image_file(
    image_path: str | Path,
    *,
    page_number: int,
    preview_directory: str | Path,
    max_dimension: int = 2400,
    run_ocr: bool = True,
    ocr_language: str = "eng",
    orientation_override_deg: int | None = None,
) -> dict[str, Any]:
    """Analyze one raster page locally and write clean/overlay preview PNGs."""
    source_path = Path(image_path)
    preview_dir = Path(preview_directory)
    if not source_path.is_file():
        raise FileNotFoundError("Source image not found: " + str(source_path))
    if not (MIN_ANALYSIS_DIMENSION <= int(max_dimension) <= MAX_ANALYSIS_DIMENSION):
        raise ValueError(f"max_dimension must be between {MIN_ANALYSIS_DIMENSION} and {MAX_ANALYSIS_DIMENSION}")
    if not re.fullmatch(r"[A-Za-z0-9_+-]{2,20}", ocr_language):
        raise ValueError("ocr_language contains unsupported characters")

    raw_bytes = source_path.read_bytes()
    source_hash = hashlib.sha256(raw_bytes).hexdigest()
    if orientation_override_deg not in (None, -90, 0, 90, 180):
        raise ValueError("orientation_override_deg must be one of -90, 0, 90, 180, or None.")

    with Image.open(source_path) as opened:
        source_image = ImageOps.exif_transpose(opened).convert("RGB")
        original_width, original_height = source_image.size
        if original_width <= 0 or original_height <= 0:
            raise ValueError("Image dimensions are invalid")
        source_gray = cv2.cvtColor(np.asarray(source_image, dtype=np.uint8), cv2.COLOR_RGB2GRAY)
        orientation_report = _detect_page_orientation(source_gray)

        if orientation_override_deg is not None:
            analysis_rotation = int(orientation_override_deg)
            orientation_report["status"] = "manual_override"
            orientation_report["recommendedRotationDeg"] = analysis_rotation
            orientation_report["message"] = "A page-specific manual right-angle rotation override was supplied. The source image remains unchanged."
        elif orientation_report["status"] == "confident":
            analysis_rotation = int(orientation_report["recommendedRotationDeg"])
        else:
            analysis_rotation = 0

        analysis_image = source_image.rotate(
            analysis_rotation,
            resample=Image.Resampling.BICUBIC,
            expand=True,
            fillcolor="white",
        ) if analysis_rotation else source_image.copy()

        scale = min(1.0, float(max_dimension) / float(max(analysis_image.size)))
        processed_width = max(1, int(round(analysis_image.width * scale)))
        processed_height = max(1, int(round(analysis_image.height * scale)))
        if (processed_width, processed_height) != analysis_image.size:
            analysis_image = analysis_image.resize(
                (processed_width, processed_height), Image.Resampling.LANCZOS
            )
        rgb = np.asarray(analysis_image, dtype=np.uint8)

    orientation_report["appliedRotationDeg"] = analysis_rotation
    orientation_report["appliedToAnalysis"] = analysis_rotation != 0
    orientation_report["sourceImageChanged"] = False
    orientation_report["coordinateFrame"] = "original-image-pixels"
    orientation_report["sourceWidthPx"] = original_width
    orientation_report["sourceHeightPx"] = original_height
    bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
    gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
    clahe = cv2.createCLAHE(clipLimit=2.0, tileGridSize=(8, 8))
    enhanced = clahe.apply(gray)
    blurred = cv2.GaussianBlur(enhanced, (3, 3), 0)
    minimum_side = min(processed_width, processed_height)
    if minimum_side < 3:
        raise ValueError("Image is too small for stable local threshold analysis; minimum side must be at least 3 pixels.")
    odd_block = min(51, max(3, (minimum_side // 35) | 1))
    if odd_block > minimum_side:
        odd_block = minimum_side if minimum_side % 2 == 1 else minimum_side - 1
    odd_block = max(3, odd_block)
    threshold = cv2.adaptiveThreshold(
        blurred, 255, cv2.ADAPTIVE_THRESH_GAUSSIAN_C,
        cv2.THRESH_BINARY_INV, odd_block, 11,
    )
    edges = cv2.Canny(enhanced, 55, 160, apertureSize=3)

    # Keep page borders and the usual bottom title-block band out of geometric
    # candidates. OCR still runs on the full page; the original image is never cropped.
    roi_left = int(round(processed_width * 0.065))
    roi_top = int(round(processed_height * 0.06))
    roi_right = int(round(processed_width * 0.96))
    roi_bottom = int(round(processed_height * 0.875))
    if roi_right - roi_left < 64 or roi_bottom - roi_top < 64:
        roi_left, roi_top, roi_right, roi_bottom = 0, 0, processed_width, processed_height
    geometry_edges = edges[roi_top:roi_bottom, roi_left:roi_right]

    min_line_length = max(24, int(min(processed_width, processed_height) * 0.03))
    max_line_gap = max(5, int(min(processed_width, processed_height) * 0.008))
    hough = cv2.HoughLinesP(
        geometry_edges, 1, np.pi / 180.0,
        threshold=max(28, int(min(processed_width, processed_height) * 0.04)),
        minLineLength=min_line_length,
        maxLineGap=max_line_gap,
    )

    internal_lines: list[tuple[int, int, int, int, float, float]] = []
    if hough is not None:
        for raw in hough[:, 0, :]:
            x1, y1, x2, y2 = [int(value) for value in raw]
            x1 += roi_left
            x2 += roi_left
            y1 += roi_top
            y2 += roi_top
            dx, dy = x2 - x1, y2 - y1
            length = math.hypot(dx, dy)
            if length < min_line_length:
                continue
            angle = _normal_angle(dx, dy)
            # Guard against residual page-frame and title-block rules at the ROI edges.
            margin = max(4, int(min(processed_width, processed_height) * 0.015))
            if ((x1 < roi_left + margin and x2 < roi_left + margin) or
                (x1 > roi_right - margin and x2 > roi_right - margin) or
                (y1 < roi_top + margin and y2 < roi_top + margin) or
                (y1 > roi_bottom - margin and y2 > roi_bottom - margin)):
                continue
            internal_lines.append((x1, y1, x2, y2, length, angle))
    internal_lines.sort(key=lambda item: item[4], reverse=True)
    internal_lines = internal_lines[:MAX_LINE_CANDIDATES]

    line_items = [{
        "x1Px": round(item[0] / scale, 2),
        "y1Px": round(item[1] / scale, 2),
        "x2Px": round(item[2] / scale, 2),
        "y2Px": round(item[3] / scale, 2),
        "lengthPx": round(item[4] / scale, 2),
        "angleDeg": round(item[5], 2),
        "verified": False,
    } for item in internal_lines]

    horizontal = [item for item in internal_lines if abs(item[5]) <= 8.0]
    vertical = [item for item in internal_lines if abs(item[5]) >= 82.0]
    intersections: list[tuple[int, int]] = []
    seen_intersections: set[tuple[int, int]] = set()
    tolerance = max(3, int(min(processed_width, processed_height) * 0.003))
    for hline in horizontal[:250]:
        hx1, hy1, hx2, hy2 = hline[:4]
        hx_min, hx_max = sorted((hx1, hx2))
        hy = int(round((hy1 + hy2) / 2.0))
        for vline in vertical[:250]:
            vx1, vy1, vx2, vy2 = vline[:4]
            vy_min, vy_max = sorted((vy1, vy2))
            vx = int(round((vx1 + vx2) / 2.0))
            if hx_min - tolerance <= vx <= hx_max + tolerance and vy_min - tolerance <= hy <= vy_max + tolerance:
                key = (int(round(vx / 5.0) * 5), int(round(hy / 5.0) * 5))
                if key not in seen_intersections:
                    seen_intersections.add(key)
                    intersections.append((vx, hy))
                    if len(intersections) >= MAX_JUNCTION_CANDIDATES:
                        break
        if len(intersections) >= MAX_JUNCTION_CANDIDATES:
            break

    junction_items = [{
        "xPx": round(x / scale, 2),
        "yPx": round(y / scale, 2),
        "classification": "crossing_or_junction_candidate",
        "verified": False,
        "message": "Image geometry alone cannot determine whether this crossing is electrically connected.",
    } for x, y in intersections]

    # Group nearby glyphs into region proposals instead of treating each character
    # contour as a separate object. These remain unclassified, unverified candidates.
    region_mask = threshold[roi_top:roi_bottom, roi_left:roi_right]
    region_kernel = cv2.getStructuringElement(cv2.MORPH_RECT, (11, 5))
    grouped_regions = cv2.morphologyEx(region_mask, cv2.MORPH_CLOSE, region_kernel, iterations=1)
    contours, _ = cv2.findContours(grouped_regions, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    region_items: list[dict[str, Any]] = []
    min_area = max(180, int(processed_width * processed_height * 0.00012))
    max_area = int(processed_width * processed_height * 0.04)
    for contour in sorted(contours, key=cv2.contourArea, reverse=True):
        x, y, width, height = cv2.boundingRect(contour)
        x += roi_left
        y += roi_top
        area = width * height
        if area < min_area or area > max_area:
            continue
        if width < 12 or height < 9:
            continue
        ratio = width / float(height)
        if ratio > 18.0 or ratio < 0.05:
            continue
        region_items.append({
            "xPx": round(x / scale, 2),
            "yPx": round(y / scale, 2),
            "widthPx": round(width / scale, 2),
            "heightPx": round(height / scale, 2),
            "areaPx": round(area / (scale * scale), 2),
            "classification": "unclassified_region_candidate",
            "verified": False,
        })
        if len(region_items) >= MAX_REGION_CANDIDATES:
            break

    # Propose circular outlines as geometry only. This often helps locate motor-like
    # symbols, but a circle is not enough to identify an IEC symbol or device tag.
    circle_blurred = cv2.GaussianBlur(enhanced, (5, 5), 1.2)
    circle_roi = circle_blurred[roi_top:roi_bottom, roi_left:roi_right]
    minimum_radius = max(6, int(minimum_side * 0.012))
    maximum_radius = max(minimum_radius + 2, int(minimum_side * 0.06))
    raw_circles = cv2.HoughCircles(
        circle_roi, cv2.HOUGH_GRADIENT,
        dp=1.2,
        minDist=max(28, int(minimum_side * 0.065)),
        param1=110,
        param2=40,
        minRadius=minimum_radius,
        maxRadius=maximum_radius,
    )
    circle_items: list[dict[str, Any]] = []
    if raw_circles is not None:
        ordered_circles = sorted(raw_circles[0], key=lambda circle: float(circle[2]), reverse=True)
        for circle in ordered_circles[:80]:
            center_x = int(round(float(circle[0]) + roi_left))
            center_y = int(round(float(circle[1]) + roi_top))
            radius = float(circle[2])
            circle_items.append({
                "centerXPx": round(center_x / scale, 2),
                "centerYPx": round(center_y / scale, 2),
                "radiusPx": round(radius / scale, 2),
                "xPx": round((center_x - radius) / scale, 2),
                "yPx": round((center_y - radius) / scale, 2),
                "widthPx": round((2.0 * radius) / scale, 2),
                "heightPx": round((2.0 * radius) / scale, 2),
                "classification": "circular_outline_candidate",
                "verified": False,
                "message": "A circular outline is a geometric clue only; it is not a verified motor or IEC symbol.",
            })

    deskew_angles = [item[5] for item in horizontal if item[4] >= min_line_length * 1.5]
    deskew_angle = float(np.median(deskew_angles)) if deskew_angles else 0.0
    deskew_confidence = "medium" if len(deskew_angles) >= 8 else "low"
    if abs(deskew_angle) < 0.15:
        deskew_angle = 0.0

    text_report = _detect_text(gray, scale, run_ocr, ocr_language)
    _map_text_items_to_source(text_report, analysis_rotation, original_width, original_height)

    # Convert all geometric evidence back to coordinates in the original, EXIF-corrected source.
    mapped_line_items: list[dict[str, Any]] = []
    for item in line_items:
        x1, y1 = _map_point_to_source(
            item["x1Px"] * scale, item["y1Px"] * scale,
            analysis_rotation, original_width, original_height, scale,
        )
        x2, y2 = _map_point_to_source(
            item["x2Px"] * scale, item["y2Px"] * scale,
            analysis_rotation, original_width, original_height, scale,
        )
        mapped_line_items.append({
            **item,
            "x1Px": round(x1, 2), "y1Px": round(y1, 2),
            "x2Px": round(x2, 2), "y2Px": round(y2, 2),
            "angleDeg": round(_normal_angle(x2 - x1, y2 - y1), 2),
            "coordinateFrame": "original-image-pixels",
        })

    mapped_junction_items: list[dict[str, Any]] = []
    for item in junction_items:
        x, y = _map_point_to_source(
            item["xPx"] * scale, item["yPx"] * scale,
            analysis_rotation, original_width, original_height, scale,
        )
        mapped_junction_items.append({
            **item, "xPx": round(x, 2), "yPx": round(y, 2),
            "coordinateFrame": "original-image-pixels",
        })

    mapped_region_items: list[dict[str, Any]] = []
    for item in region_items:
        x, y, width, height = _map_box_to_source(
            item["xPx"] * scale, item["yPx"] * scale,
            item["widthPx"] * scale, item["heightPx"] * scale,
            analysis_rotation, original_width, original_height, scale,
        )
        mapped_region_items.append({
            **item,
            "xPx": round(x, 2), "yPx": round(y, 2),
            "widthPx": round(width, 2), "heightPx": round(height, 2),
            "coordinateFrame": "original-image-pixels",
        })

    mapped_circle_items: list[dict[str, Any]] = []
    for item in circle_items:
        center_x, center_y = _map_point_to_source(
            item["centerXPx"] * scale, item["centerYPx"] * scale,
            analysis_rotation, original_width, original_height, scale,
        )
        radius = float(item["radiusPx"])
        mapped_circle_items.append({
            **item,
            "centerXPx": round(center_x, 2), "centerYPx": round(center_y, 2),
            "xPx": round(center_x - radius, 2), "yPx": round(center_y - radius, 2),
            "coordinateFrame": "original-image-pixels",
        })

    roi_x, roi_y, roi_width, roi_height = _map_box_to_source(
        roi_left, roi_top, roi_right - roi_left, roi_bottom - roi_top,
        analysis_rotation, original_width, original_height, scale,
    )

    preview_dir.mkdir(parents=True, exist_ok=True)
    page_name = f"page_{page_number:03d}"
    clean_name = page_name + "_clean.png"
    overlay_name = page_name + "_overlay.png"
    clean = cv2.cvtColor(255 - threshold, cv2.COLOR_GRAY2BGR)
    overlay = bgr.copy()
    for x1, y1, x2, y2, _length, _angle in internal_lines[:250]:
        cv2.line(overlay, (x1, y1), (x2, y2), (255, 110, 30), 1, cv2.LINE_AA)
    for x, y in intersections[:250]:
        cv2.circle(overlay, (x, y), 5, (0, 165, 255), 2, cv2.LINE_AA)
    for candidate in circle_items[:80]:
        center = (
            int(round(candidate["centerXPx"] * scale)),
            int(round(candidate["centerYPx"] * scale)),
        )
        radius = int(round(candidate["radiusPx"] * scale))
        cv2.circle(overlay, center, radius, (40, 220, 80), 2, cv2.LINE_AA)
        cv2.circle(overlay, center, 2, (40, 220, 80), -1, cv2.LINE_AA)
    for item in region_items[:100]:
        x = int(round(item["xPx"] * scale))
        y = int(round(item["yPx"] * scale))
        width = int(round(item["widthPx"] * scale))
        height = int(round(item["heightPx"] * scale))
        cv2.rectangle(overlay, (x, y), (x + width, y + height), (180, 80, 255), 1, cv2.LINE_AA)
    encoded_clean_ok, encoded_clean = cv2.imencode(".png", clean)
    if not encoded_clean_ok:
        raise OSError("Could not encode cleaned image preview")
    (preview_dir / clean_name).write_bytes(encoded_clean.tobytes())
    encoded_overlay_ok, encoded_overlay = cv2.imencode(".png", overlay)
    if not encoded_overlay_ok:
        raise OSError("Could not encode line/region overlay preview")
    (preview_dir / overlay_name).write_bytes(encoded_overlay.tobytes())

    return {
        "pageNumber": int(page_number),
        "sourceFile": source_path.name,
        "sourceSha256": source_hash,
        "image": {
            "widthPx": original_width,
            "heightPx": original_height,
            "processedWidthPx": processed_width,
            "processedHeightPx": processed_height,
            "scale": round(scale, 6),
            "analysisRotationDeg": analysis_rotation,
        },
        "preprocessing": {
            "exifOrientationApplied": True,
            "grayscale": True,
            "contrastEnhancement": "CLAHE",
            "adaptiveThreshold": True,
            "orientationDetection": orientation_report,
            "deskew": {
                "recommendedRotationDeg": round(-deskew_angle, 3),
                "confidence": deskew_confidence,
                "supportingLineCount": len(deskew_angles),
                "applied": False,
            },
            "geometryAnalysisRegionPx": {
                "left": round(roi_x, 2),
                "top": round(roi_y, 2),
                "right": round(roi_x + roi_width, 2),
                "bottom": round(roi_y + roi_height, 2),
                "coordinateFrame": "original-image-pixels",
                "note": "The page-frame and title-block exclusion is applied to the analysis-oriented copy; these bounds are mapped back to original-image pixel coordinates.",
            },
        },
        "lineSegments": mapped_line_items,
        "junctionCandidates": mapped_junction_items,
        "regionCandidates": mapped_region_items,
        "shapeAnalysis": {
            "status": "geometric_candidates",
            "circleCandidateCount": len(mapped_circle_items),
            "circleCandidates": mapped_circle_items,
            "message": "Circular geometry is reported without semantic symbol recognition; candidates are never treated as verified IEC symbols.",
        },
        "textAnalysis": text_report,
        "symbolAnalysis": {
            "status": "not_configured",
            "candidates": [],
            "message": "No trained/curated local electrical-symbol detector is configured. Region proposals are not treated as recognized symbols.",
        },
        "electricalConnections": [],
        "review": {
            "required": True,
            "verifiedObjectsCreated": 0,
            "electricalConnectionsInferred": 0,
            "message": "All candidates are unverified. Hough-line intersections are not assumed to be electrical junctions.",
        },
        "previewFiles": {"clean": clean_name, "overlay": overlay_name},
    }
