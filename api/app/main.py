from __future__ import annotations

import json
import io
import asyncio
import os
import re
import shutil
import uuid
import zipfile
import threading

import cv2
from urllib.parse import urlsplit
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

from fastapi import Depends, FastAPI, File, Form, HTTPException, Request as FastAPIRequest, UploadFile
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from PIL import Image, UnidentifiedImageError

from .local_vision import analyze_image_file

APP_DIR = Path(__file__).resolve().parent.parent
MAX_MODEL_BYTES = 10 * 1024 * 1024
MAX_ZIP_BYTES = 150 * 1024 * 1024
MAX_ZIP_ENTRIES = 2000
MAX_JOB_IMAGE_BYTES = 600 * 1024 * 1024
MAX_IMAGE_PIXELS = 150_000_000
Image.MAX_IMAGE_PIXELS = MAX_IMAGE_PIXELS
_JOB_LOCKS: dict[str, threading.RLock] = {}
_JOB_LOCKS_GUARD = threading.Lock()
PACKAGE_DIR = APP_DIR.parent
WEB_UI_PATH = PACKAGE_DIR / "web" / "index.html"
CONFIG_PATH = APP_DIR / "api_config.json"
security = HTTPBearer(auto_error=False)
app = FastAPI(
    title="EPLAN Image-to-Project API",
    version="0.1.0",
    description=(
        "Local API for receiving drawing images, storing a reviewed engineering model, "
        "validating it against EPLAN 2022, and invoking a fixed allow-listed EPLAN Add-in action. "
        "Image understanding itself is performed by the vision/engineering analysis stage; this API does not infer wires from pixels."
    ),
)


def load_config() -> dict[str, Any]:
    if not CONFIG_PATH.exists():
        raise RuntimeError(f"API config is missing: {CONFIG_PATH}. Run the package RUN.bat first.")
    data = json.loads(CONFIG_PATH.read_text(encoding="utf-8-sig"))
    required = ("api_token", "bridge_config_path", "workspace_root")
    missing = [k for k in required if not data.get(k)]
    if missing:
        raise RuntimeError("Missing API config keys: " + ", ".join(missing))
    return data


def config() -> dict[str, Any]:
    try:
        return load_config()
    except Exception as exc:
        raise HTTPException(status_code=503, detail=str(exc))


def job_lock(job_id: str) -> threading.RLock:
    canonical = str(uuid.UUID(job_id))
    with _JOB_LOCKS_GUARD:
        lock = _JOB_LOCKS.get(canonical)
        if lock is None:
            lock = threading.RLock()
            _JOB_LOCKS[canonical] = lock
        return lock


def save_json_atomic(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_name(path.name + ".tmp-" + uuid.uuid4().hex)
    try:
        temp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
        os.replace(temp, path)
    finally:
        temp.unlink(missing_ok=True)


def job_root() -> Path:
    root = Path(config()["workspace_root"]) / "jobs"
    root.mkdir(parents=True, exist_ok=True)
    return root


def job_dir(job_id: str) -> Path:
    try:
        canonical = str(uuid.UUID(job_id))
    except Exception:
        raise HTTPException(status_code=400, detail="job_id must be a UUID")
    root = job_root().resolve()
    target = (root / canonical).resolve()
    if root not in target.parents:
        raise HTTPException(status_code=400, detail="Invalid job path")
    if not target.is_dir():
        raise HTTPException(status_code=404, detail="Job not found")
    return target


def read_job(path: Path) -> dict[str, Any]:
    f = path / "job.json"
    if not f.exists():
        raise HTTPException(status_code=404, detail="Job metadata is missing")
    return json.loads(f.read_text(encoding="utf-8"))


def write_job(path: Path, data: dict[str, Any]) -> None:
    data["updatedAt"] = datetime.now(timezone.utc).isoformat()
    save_json_atomic(path / "job.json", data)


async def require_auth(credentials: HTTPAuthorizationCredentials | None = Depends(security)) -> str:
    if credentials is None or credentials.scheme.lower() != "bearer":
        raise HTTPException(status_code=401, detail="Authorization: Bearer <API token> is required")
    expected = str(config()["api_token"])
    if len(expected) < 40:
        raise HTTPException(status_code=503, detail="API token configuration is too short; run RUN.bat to generate a secure token")
    if not secrets_equal(credentials.credentials, expected):
        raise HTTPException(status_code=401, detail="Invalid API token")
    return credentials.credentials


def secrets_equal(a: str, b: str) -> bool:
    import hmac
    return hmac.compare_digest(a.encode("utf-8"), b.encode("utf-8"))


def bridge_request(method: str, path: str, payload: dict[str, Any] | None = None, timeout: int = 30) -> dict[str, Any]:
    cfg = config()
    bridge_cfg_path = Path(cfg["bridge_config_path"])
    if not bridge_cfg_path.is_file():
        raise HTTPException(status_code=503, detail=f"Bridge config not found: {bridge_cfg_path}")
    try:
        bridge_cfg = json.loads(bridge_cfg_path.read_text(encoding="utf-8-sig"))
    except (OSError, json.JSONDecodeError) as exc:
        raise HTTPException(status_code=503, detail=f"Bridge config is unreadable: {exc}")
    token = str(bridge_cfg.get("token", ""))
    if len(token) < 32 or "\r" in token or "\n" in token:
        raise HTTPException(status_code=503, detail="Local Bridge token is missing/invalid")
    base = str(cfg.get("bridge_url", "http://127.0.0.1:8765")).rstrip("/")
    parsed = urlsplit(base)
    try:
        port = parsed.port
    except ValueError:
        raise HTTPException(status_code=503, detail="Bridge URL contains an invalid port")
    if (parsed.scheme != "http" or parsed.hostname not in {"127.0.0.1", "localhost", "::1"}
            or parsed.username or parsed.password or parsed.query or parsed.fragment
            or parsed.path not in {"", "/"} or (port is not None and not (1 <= port <= 65535))):
        raise HTTPException(status_code=503, detail="Bridge URL must be a plain HTTP loopback address (127.0.0.1/localhost/::1)")
    if not path.startswith("/") or path.startswith("//") or "\r" in path or "\n" in path:
        raise HTTPException(status_code=500, detail="Invalid internal Bridge route")
    body = None if payload is None else json.dumps(payload, ensure_ascii=False, allow_nan=False).encode("utf-8")
    headers = {"Authorization": "Bearer " + token, "Accept": "application/json"}
    if body is not None:
        headers["Content-Type"] = "application/json; charset=utf-8"
    req = Request(base + path, data=body, headers=headers, method=method.upper())
    try:
        with urlopen(req, timeout=timeout) as response:
            raw = response.read(2 * 1024 * 1024 + 1)
    except HTTPError as exc:
        detail = exc.read(8192).decode("utf-8", "replace")
        raise HTTPException(status_code=502, detail=f"Bridge HTTP {exc.code}: {detail}")
    except (URLError, TimeoutError, OSError) as exc:
        raise HTTPException(status_code=503, detail=f"Cannot reach local EPLAN Bridge: {exc}")
    if len(raw) > 2 * 1024 * 1024:
        raise HTTPException(status_code=502, detail="Bridge response exceeded 2 MB")
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise HTTPException(status_code=502, detail="Bridge returned an invalid UTF-8/JSON response")
    if not isinstance(data, dict):
        raise HTTPException(status_code=502, detail="Bridge response was not a JSON object")
    return data


def clean_name(value: str) -> str:
    value = re.sub(r"[^A-Za-z0-9 _-]", "_", (value or "")).strip()
    value = re.sub(r"\s+", " ", value)
    if not value:
        raise HTTPException(status_code=422, detail="project_name is required")
    return value[:64].rstrip()


def validate_model_local(model: Any, image_files: set[str]) -> list[str]:
    """Validate reviewed drawing objects and explicit pin-to-pin connection routes.

    This function does not infer symbols or connectivity from pixels. Every native
    connection must identify two symbol IDs, zero-based graphical pin indices,
    verified confidence and a route whose waypoints are reviewed engineering data.
    """
    errors: list[str] = []
    if not isinstance(model, dict):
        return ["Model must be a JSON object"]
    if model.get("schemaVersion") != "1.0":
        errors.append("schemaVersion must be '1.0'")
    project = model.get("project")
    if not isinstance(project, dict):
        errors.append("project object is required")
    else:
        name = project.get("name")
        if not isinstance(name, str) or name != name.strip() or not re.fullmatch(r"[A-Za-z0-9 _-]{1,64}", name):
            errors.append("project.name must be a 1-64 character safe string without leading or trailing spaces")
        template_path = project.get("templatePath")
        if not isinstance(template_path, str) or not template_path.strip():
            errors.append("project.templatePath must be selected from EPLAN capabilities")
    pages = model.get("pages")
    if not isinstance(pages, list) or not (1 <= len(pages) <= 200):
        return errors + ["pages must contain between 1 and 200 page objects"]
    seen: set[int] = set()
    for page_index, page in enumerate(pages, start=1):
        if not isinstance(page, dict):
            errors.append(f"Page entry {page_index} must be an object")
            continue
        raw_number = page.get("pageNumber")
        if isinstance(raw_number, bool) or not isinstance(raw_number, int):
            number = 0
            errors.append(f"Page entry {page_index}: pageNumber must be an integer")
        else:
            number = raw_number
            if not (1 <= number <= 9999) or number in seen:
                errors.append(f"pageNumber {number} is invalid or duplicated")
        seen.add(number)
        if page.get("documentType") != "Circuit":
            errors.append(f"Page {number}: documentType must explicitly be Circuit")
        source = page.get("sourceFile")
        if source is not None:
            if not isinstance(source, str) or source not in image_files:
                errors.append(f"Page {number}: sourceFile does not belong to this job: {source}")
        description = page.get("description")
        if description is not None and (not isinstance(description, str) or len(description) > 1024):
            errors.append(f"Page {number}: description must be a string with at most 1024 characters")
        page_arrays: dict[str, list[Any]] = {}
        for field_name in ("symbols", "texts", "graphicsLines", "connections"):
            field_value = page.get(field_name, [])
            if field_value is None:
                field_value = []
            if not isinstance(field_value, list):
                errors.append(f"Page {number}: {field_name} must be an array")
                page_arrays[field_name] = []
            else:
                page_arrays[field_name] = field_value
                if len(field_value) > 5000:
                    errors.append(f"Page {number}: {field_name} cannot contain more than 5000 items")
        symbol_ids: set[str] = set()
        for symbol in page_arrays["symbols"]:
            if not isinstance(symbol, dict):
                errors.append(f"Page {number}: invalid symbol entry")
                continue
            tag = symbol.get("deviceTag", "?")
            if symbol.get("verified") is not True:
                errors.append(f"Page {number}: symbol {tag} is not marked verified")
            confidence = symbol.get("confidence")
            if isinstance(confidence, bool) or not isinstance(confidence, (int, float)) or not (0.90 <= float(confidence) <= 1.0):
                errors.append(f"Page {number}: symbol {tag} confidence must be a number from 0.90 to 1.00")
            symbol_id = symbol.get("id")
            if symbol_id is not None:
                if not isinstance(symbol_id, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}", symbol_id):
                    errors.append(f"Page {number}: symbol {tag} id must be a safe identifier of 1-128 characters")
                elif symbol_id in symbol_ids:
                    errors.append(f"Page {number}: duplicate symbol id {symbol_id}")
                else:
                    symbol_ids.add(symbol_id)
            rotation = symbol.get("rotationDeg", 0)
            if isinstance(rotation, bool) or not isinstance(rotation, int) or rotation not in (0, 90, 180, 270):
                errors.append(f"Page {number}: symbol {tag} rotationDeg must be 0, 90, 180 or 270")
            for field in ("library", "symbol", "deviceTag"):
                value = symbol.get(field)
                if not isinstance(value, str) or not value.strip() or len(value) > 255:
                    errors.append(f"Page {number}: symbol {tag} requires {field} as a non-empty string (max 255 chars)")
            visible_name = symbol.get("visibleName")
            if visible_name is not None and (not isinstance(visible_name, str) or len(visible_name) > 255):
                errors.append(f"Page {number}: visibleName must be a string with at most 255 characters")
            variant = symbol.get("variant", 0)
            if isinstance(variant, bool) or not isinstance(variant, int) or not (0 <= variant <= 999):
                errors.append(f"Page {number}: symbol {tag} variant must be an integer from 0 to 999")
            if not finite_coord(symbol.get("xMm")) or not finite_coord(symbol.get("yMm")):
                errors.append(f"Page {number}: symbol {tag} has invalid xMm/yMm")
            pin_designations = symbol.get("pinDesignations", [])
            if pin_designations is None:
                pin_designations = []
            if not isinstance(pin_designations, list):
                errors.append(f"Page {number}: symbol {tag} pinDesignations must be an array")
                pin_designations = []
            if len(pin_designations) > 1024:
                errors.append(f"Page {number}: symbol {tag} pinDesignations cannot contain more than 1024 entries")
            seen_designation_indexes: set[int] = set()
            for designation_index, pin_designation in enumerate(pin_designations, start=1):
                if not isinstance(pin_designation, dict):
                    errors.append(f"Page {number}: symbol {tag} pin designation entry {designation_index} must be an object")
                    continue
                pin_index = pin_designation.get("pinIndex")
                if isinstance(pin_index, bool) or not isinstance(pin_index, int) or not (0 <= pin_index <= 1024):
                    errors.append(f"Page {number}: symbol {tag} pin designation {designation_index} pinIndex must be a zero-based Function.Pins index from 0 to 1024")
                elif pin_index in seen_designation_indexes:
                    errors.append(f"Page {number}: symbol {tag} has duplicate pin designation index {pin_index}")
                else:
                    seen_designation_indexes.add(pin_index)
                designation = pin_designation.get("designation")
                if not isinstance(designation, str) or not designation.strip() or len(designation) > 255:
                    errors.append(f"Page {number}: symbol {tag} pin designation {designation_index} must be a non-empty string with at most 255 characters")
                if pin_designation.get("verified") is not True:
                    errors.append(f"Page {number}: symbol {tag} pin designation {designation_index} is not verified")
                pin_confidence = pin_designation.get("confidence")
                if isinstance(pin_confidence, bool) or not isinstance(pin_confidence, (int, float)) or not (0.90 <= float(pin_confidence) <= 1.0):
                    errors.append(f"Page {number}: symbol {tag} pin designation {designation_index} confidence must be a number from 0.90 to 1.00")
        for text_item in page_arrays["texts"]:
            if not isinstance(text_item, dict):
                errors.append(f"Page {number}: invalid text entry")
                continue
            text_value = text_item.get("text")
            if text_item.get("verified") is not True:
                errors.append(f"Page {number}: text item is not verified")
            if not isinstance(text_value, str) or not text_value.strip() or len(text_value) > 4096:
                errors.append(f"Page {number}: text must be a non-empty string with max 4096 chars")
            height = text_item.get("heightMm")
            if isinstance(height, bool) or not isinstance(height, (int, float)) or not (0 < float(height) <= 50):
                errors.append(f"Page {number}: heightMm must be a number >0 and <=50")
            if not finite_coord(text_item.get("xMm")) or not finite_coord(text_item.get("yMm")):
                errors.append(f"Page {number}: text coordinates are invalid")
        connection_ids: set[str] = set()
        for connection_index, connection in enumerate(page_arrays["connections"], start=1):
            if not isinstance(connection, dict):
                errors.append(f"Page {number}: connection entry {connection_index} must be an object")
                continue
            connection_id = connection.get("id")
            if not isinstance(connection_id, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}", connection_id):
                errors.append(f"Page {number}: connection {connection_index} id must be a safe identifier of 1-128 characters")
            elif connection_id in connection_ids:
                errors.append(f"Page {number}: duplicate connection id {connection_id}")
            else:
                connection_ids.add(connection_id)
            if connection.get("verified") is not True:
                errors.append(f"Page {number}: connection {connection_id} is not marked verified")
            confidence = connection.get("confidence")
            if isinstance(confidence, bool) or not isinstance(confidence, (int, float)) or not (0.90 <= float(confidence) <= 1.0):
                errors.append(f"Page {number}: connection {connection_id} confidence must be a number from 0.90 to 1.00")

            def validate_endpoint(endpoint: Any, label: str) -> tuple[str | None, int | None]:
                if not isinstance(endpoint, dict):
                    errors.append(f"Page {number}: connection {connection_id} {label} endpoint must be an object")
                    return None, None
                symbol_id = endpoint.get("symbolId")
                pin_index = endpoint.get("pinIndex")
                if not isinstance(symbol_id, str) or symbol_id not in symbol_ids:
                    errors.append(f"Page {number}: connection {connection_id} {label} symbolId must reference a symbol on this page")
                    symbol_id = None
                if isinstance(pin_index, bool) or not isinstance(pin_index, int) or not (0 <= pin_index <= 1024):
                    errors.append(f"Page {number}: connection {connection_id} {label} pinIndex must be a zero-based logical Function.Pins index from 0 to 1024")
                    pin_index = None
                return symbol_id, pin_index

            source_id, source_pin = validate_endpoint(connection.get("from"), "from")
            target_id, target_pin = validate_endpoint(connection.get("to"), "to")
            if source_id is not None and source_pin is not None and source_id == target_id and source_pin == target_pin:
                errors.append(f"Page {number}: connection {connection_id} cannot connect a pin to itself")

            waypoints = connection.get("waypoints", [])
            if not isinstance(waypoints, list) or len(waypoints) > 998:
                errors.append(f"Page {number}: connection {connection_id} waypoints must be an array with at most 998 points")
                waypoints = []
            previous = None
            for point_index, point in enumerate(waypoints, start=1):
                if not isinstance(point, dict) or not finite_coord(point.get("xMm")) or not finite_coord(point.get("yMm")):
                    errors.append(f"Page {number}: connection {connection_id} waypoint {point_index} has invalid xMm/yMm")
                    continue
                current = (float(point["xMm"]), float(point["yMm"]))
                if previous is not None and current == previous:
                    errors.append(f"Page {number}: connection {connection_id} contains consecutive duplicate waypoints")
                previous = current
        for line in page_arrays["graphicsLines"]:
            if not isinstance(line, dict) or line.get("verified") is not True:
                errors.append(f"Page {number}: every graphical line needs explicit verification")
                continue
            points = line.get("points")
            if not isinstance(points, list) or len(points) < 2 or len(points) > 1000:
                errors.append(f"Page {number}: a graphical line needs between 2 and 1000 points")
                continue
            for point in points:
                if not isinstance(point, dict) or not finite_coord(point.get("xMm")) or not finite_coord(point.get("yMm")):
                    errors.append(f"Page {number}: graphical line has invalid point")
        source_image_only = page.get("sourceImageOnly", False)
        if not isinstance(source_image_only, bool):
            errors.append(f"Page {number}: sourceImageOnly must be a boolean")
            source_image_only = False
        if source_image_only:
            if not isinstance(source, str) or source not in image_files:
                errors.append(f"Page {number}: source-image page requires a valid sourceFile from this Job")
            for field_name in ("sourceWidthPx", "sourceHeightPx"):
                dimension = page.get(field_name)
                if isinstance(dimension, bool) or not isinstance(dimension, int) or not (1 <= dimension <= 50000):
                    errors.append(f"Page {number}: {field_name} must be an integer from 1 to 50000")
            if any(page_arrays[key] for key in ("symbols", "texts", "graphicsLines", "connections")):
                errors.append(f"Page {number}: sourceImageOnly pages cannot contain vector objects or electrical connections")
        content_count = sum(len(page_arrays[key]) for key in ("symbols", "texts", "graphicsLines", "connections"))
        if content_count == 0 and not source_image_only:
            errors.append(f"Page {number}: no analyzed drawing objects were supplied; an empty draft cannot be built as a schematic")
    return errors


def finite_coord(value: Any) -> bool:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return False
    n = float(value)
    return -10000 <= n <= 10000 and n == n and abs(n) != float("inf")


@app.get("/", include_in_schema=False)
def control_panel():
    """Serve the local camera/upload workflow UI from the same-origin API host."""
    from fastapi.responses import FileResponse
    if not WEB_UI_PATH.is_file():
        raise HTTPException(status_code=503, detail=f"Control panel is missing: {WEB_UI_PATH}")
    return FileResponse(WEB_UI_PATH, media_type="text/html", headers={"Cache-Control": "no-store"})


@app.get("/health")
def health() -> dict[str, Any]:
    return {"ok": True, "service": "EPLAN Image-to-Project API", "version": app.version,
            "bind": "127.0.0.1", "controlPanel": "/", "packageRoot": str(PACKAGE_DIR.resolve())}


@app.get("/v1/eplan/capabilities", dependencies=[Depends(require_auth)])
def capabilities() -> dict[str, Any]:
    result = bridge_request("GET", "/image-project/capabilities", timeout=40)
    if result.get("ok") is not True:
        raise HTTPException(status_code=502, detail=result)
    return result


@app.get("/v1/eplan/symbol-pins", dependencies=[Depends(require_auth)])
def eplan_symbol_pins() -> dict[str, Any]:
    """Read the embedded EPLAN pin catalog through the already-registered capabilities action."""
    result = bridge_request("GET", "/image-project/symbol-pins", timeout=60)
    if result.get("ok") is not True:
        raise HTTPException(status_code=502, detail=result)
    catalog = result.get("symbolPinCatalog")
    if not isinstance(catalog, dict):
        raise HTTPException(status_code=502, detail={
            "ok": False,
            "stage": "read_only_symbol_pin_catalog",
            "error": "The active EPLAN Add-in did not include the embedded symbolPinCatalog in its capabilities report. Rebuild and reload the package Add-in.",
            "capabilities": result,
        })
    catalog = dict(catalog)
    catalog["bridgeAction"] = result.get("bridgeAction", "EplanImageProjectCapabilities")
    catalog["catalogTransport"] = "embedded-in-capabilities"
    if catalog.get("ok") is not True:
        raise HTTPException(status_code=502, detail=catalog)
    return catalog


@app.post("/v1/jobs", dependencies=[Depends(require_auth)])
async def create_job(
    request: FastAPIRequest,
    files: list[UploadFile] = File(...),
    project_name: str = Form("Image_Rebuild"),
) -> dict[str, Any]:
    if not files or len(files) > 150:
        raise HTTPException(status_code=422, detail="Upload between 1 and 150 image files or ZIP archives")
    project_name = clean_name(project_name)
    job_id = str(uuid.uuid4())
    folder = job_root() / job_id
    source_dir = folder / "source"
    archive_dir = folder / "archives"
    source_dir.mkdir(parents=True, exist_ok=False)
    archive_dir.mkdir(parents=True, exist_ok=True)
    saved: list[dict[str, Any]] = []
    archives: list[str] = []
    total = 0

    def save_and_verify_image(image_bytes: bytes, original_name: str) -> None:
        nonlocal total
        if len(image_bytes) > 30 * 1024 * 1024:
            raise HTTPException(status_code=413, detail=f"Image {original_name} exceeds 30 MB")
        extension = Path(original_name).suffix.lower()
        if extension not in {".png", ".jpg", ".jpeg", ".tif", ".tiff", ".bmp"}:
            raise HTTPException(status_code=415, detail=f"Unsupported image format: {original_name}")
        total += len(image_bytes)
        if total > MAX_JOB_IMAGE_BYTES:
            raise HTTPException(status_code=413, detail="Job exceeds 600 MB total image data")
        index = len(saved) + 1
        stored_name = f"page_{index:03d}{extension}"
        target = source_dir / stored_name
        target.write_bytes(image_bytes)
        try:
            with Image.open(target) as im:
                width, height = im.size
                fmt = im.format
                if width <= 0 or height <= 0 or width * height > MAX_IMAGE_PIXELS:
                    raise HTTPException(status_code=413, detail=f"Image dimensions are invalid or exceed the {MAX_IMAGE_PIXELS:,}-pixel safety limit: {original_name}")
                im.verify()
        except (UnidentifiedImageError, OSError, Image.DecompressionBombError) as exc:
            target.unlink(missing_ok=True)
            raise HTTPException(status_code=415, detail=f"Invalid or unreadable image {original_name}: {exc}")
        stem = Path(original_name).stem
        match = re.search(r"(?:page|sheet|photo|scan|drawing|dwg|p)[ _-]?(\d{1,4})(?:\D|$)", stem, re.IGNORECASE)
        if not match:
            match = re.match(r"^(\d{1,4})(?:\D|$)", stem)
        inferred_page = int(match.group(1)) if match else None
        saved.append({"index": index, "originalName": original_name, "storedName": stored_name,
                      "inferredPageNumber": inferred_page, "bytes": len(image_bytes),
                      "width": width, "height": height, "format": fmt})

    try:
        for source_index, upload in enumerate(files, start=1):
            extension = Path(upload.filename or "").suffix.lower()
            if extension == ".zip":
                archive_data = await upload.read(150 * 1024 * 1024 + 1)
                if len(archive_data) > MAX_ZIP_BYTES:
                    raise HTTPException(status_code=413, detail=f"ZIP archive {upload.filename} exceeds 150 MB compressed size")
                if not archive_data:
                    raise HTTPException(status_code=400, detail=f"ZIP archive {upload.filename} is empty")
                archive_name = f"source_{source_index:03d}.zip"
                (archive_dir / archive_name).write_bytes(archive_data)
                archives.append(archive_name)
                try:
                    with zipfile.ZipFile(io.BytesIO(archive_data), "r") as zf:
                        infos = zf.infolist()
                        if len(infos) > MAX_ZIP_ENTRIES:
                            raise HTTPException(status_code=413, detail=f"ZIP archive {upload.filename} contains too many entries (max {MAX_ZIP_ENTRIES})")
                        image_members = []
                        uncompressed_total = 0
                        for archive_position, info in enumerate(infos):
                            if info.file_size < 0 or info.compress_size < 0:
                                raise HTTPException(status_code=415, detail=f"ZIP archive {upload.filename} contains invalid size metadata")
                            if info.file_size > 0:
                                ratio = info.file_size / max(1, info.compress_size)
                                if ratio > 1000:
                                    raise HTTPException(status_code=413, detail=f"ZIP member {info.filename} has an unsafe compression ratio")
                                uncompressed_total += info.file_size
                                if uncompressed_total > MAX_JOB_IMAGE_BYTES:
                                    raise HTTPException(status_code=413, detail="ZIP archive expands beyond the 600 MB job limit")
                            if info.is_dir():
                                continue
                            inner_name = Path(info.filename.replace("\\", "/")).name
                            inner_ext = Path(inner_name).suffix.lower()
                            if inner_ext not in {".png", ".jpg", ".jpeg", ".tif", ".tiff", ".bmp"}:
                                continue
                            image_members.append((archive_position, info, inner_name))

                        # ZIPs often store photo_10 before photo_1 lexicographically.
                        # Natural filename ordering preserves the intended engineering page order.
                        def natural_key(value: str):
                            # Typed tuple parts avoid int-vs-string comparison errors
                            # when an archive mixes numbered and unnumbered filenames.
                            return [(0, int(part)) if part.isdigit() else (1, part.casefold())
                                    for part in re.split(r"(\d+)", value)]

                        def member_order(item):
                            archive_position, info, inner_name = item
                            stem = Path(inner_name).stem
                            match = re.search(r"(?:page|sheet|photo|scan|drawing|dwg|p)[ _-]?(\d{1,4})(?:\D|$)", stem, re.IGNORECASE)
                            if not match:
                                match = re.match(r"^(\d{1,4})(?:\D|$)", stem)
                            if match:
                                return (0, int(match.group(1)), natural_key(info.filename), archive_position)
                            return (1, 0, natural_key(info.filename), archive_position)

                        image_members.sort(key=member_order)
                        for archive_position, info, inner_name in image_members:
                            if info.file_size <= 0 or info.file_size > 30 * 1024 * 1024:
                                raise HTTPException(status_code=413, detail=f"ZIP member {inner_name} is empty or exceeds 30 MB")
                            if len(saved) >= 150:
                                raise HTTPException(status_code=413, detail="A job cannot contain more than 150 images")
                            with zf.open(info, "r") as source:
                                image_bytes = source.read(30 * 1024 * 1024 + 1)
                            save_and_verify_image(image_bytes, inner_name)
                except zipfile.BadZipFile as exc:
                    raise HTTPException(status_code=415, detail=f"Invalid ZIP archive {upload.filename}: {exc}")
            else:
                if extension not in {".png", ".jpg", ".jpeg", ".tif", ".tiff", ".bmp"}:
                    raise HTTPException(status_code=415, detail=f"Unsupported file format: {extension}. Upload image files or ZIP.")
                image_bytes = await upload.read(30 * 1024 * 1024 + 1)
                save_and_verify_image(image_bytes, upload.filename or f"image_{source_index}{extension}")
            if len(saved) > 150:
                raise HTTPException(status_code=413, detail="A job cannot contain more than 150 images")
        if not saved:
            raise HTTPException(status_code=422, detail="No supported image files were found in the upload")
        now = datetime.now(timezone.utc).isoformat()
        metadata = {"jobId": job_id, "projectName": project_name, "status": "images_received",
                    "createdAt": now, "updatedAt": now, "images": saved, "archives": archives,
                    "imageCount": len(saved), "totalBytes": total, "modelReady": False,
                    "validated": False, "buildStarted": False}
        write_job(folder, metadata)
        return {"ok": True, "jobId": job_id, "imageCount": len(saved), "totalBytes": total,
                "archivesStored": archives, "status": metadata["status"],
                "next": f"PUT /v1/jobs/{job_id}/model"}
    except Exception:
        shutil.rmtree(folder, ignore_errors=True)
        raise


def _analysis_page_numbers(images: list[dict[str, Any]]) -> list[tuple[int, dict[str, Any]]]:
    proposed: list[int] = []
    for index, item in enumerate(images, start=1):
        value = item.get("inferredPageNumber")
        proposed.append(value if isinstance(value, int) and not isinstance(value, bool) and value > 0 else index)
    if len(set(proposed)) != len(proposed):
        proposed = list(range(1, len(images) + 1))
    return list(zip(proposed, images))


def _analyze_job_images(canonical: str, payload: dict[str, Any]) -> dict[str, Any]:
    with job_lock(canonical):
        folder = job_dir(canonical)
        metadata = read_job(folder)
        if metadata.get("buildStarted") is True:
            raise HTTPException(status_code=409, detail="Image analysis is read-only, but this Job is locked because an EPLAN build attempt has already started.")
        images = metadata.get("images")
        if not isinstance(images, list) or not images:
            raise HTTPException(status_code=422, detail="This Job has no source images to analyze.")

        page_items = _analysis_page_numbers(images)
        requested_pages = payload.get("pages", [])
        all_available_pages = {number for number, _item in page_items}
        orientation_overrides = payload.get("orientationOverrides", {})
        override_pages = {int(key) for key in orientation_overrides}
        unknown_override_pages = sorted(override_pages - all_available_pages)
        if unknown_override_pages:
            raise HTTPException(
                status_code=422,
                detail="Orientation overrides reference pages not present in this Job: " + ", ".join(map(str, unknown_override_pages)),
            )
        if requested_pages:
            unselected_override_pages = sorted(override_pages - set(requested_pages))
            if unselected_override_pages:
                raise HTTPException(
                    status_code=422,
                    detail="Orientation overrides reference pages not selected for this analysis: " + ", ".join(map(str, unselected_override_pages)),
                )
        if requested_pages:
            available = {number for number, _item in page_items}
            missing = sorted(set(requested_pages) - available)
            if missing:
                raise HTTPException(status_code=422, detail="Requested page numbers are not present in this Job: " + ", ".join(map(str, missing)))
            page_items = [(number, item) for number, item in page_items if number in set(requested_pages)]

        max_dimension = payload.get("maxDimension", 2400)
        if isinstance(max_dimension, bool) or not isinstance(max_dimension, int) or not (640 <= max_dimension <= 4000):
            raise HTTPException(status_code=422, detail="maxDimension must be an integer from 640 to 4000.")
        run_ocr = payload.get("runOcr", False)
        if not isinstance(run_ocr, bool):
            raise HTTPException(status_code=422, detail="runOcr must be a boolean.")
        ocr_language = payload.get("ocrLanguage", "eng")
        if not isinstance(ocr_language, str) or not re.fullmatch(r"[A-Za-z0-9_+-]{2,20}", ocr_language):
            raise HTTPException(status_code=422, detail="ocrLanguage must be a safe Tesseract language code.")

        source_root = (folder / "source").resolve()
        analysis_root = folder / "analysis"
        preview_root = analysis_root / "previews"
        preview_root.mkdir(parents=True, exist_ok=True)
        page_reports: list[dict[str, Any]] = []

        for page_number, image_item in page_items:
            stored_name = image_item.get("storedName")
            if not isinstance(stored_name, str) or Path(stored_name).name != stored_name or stored_name in {"", ".", ".."}:
                page_reports.append({
                    "pageNumber": page_number, "status": "failed",
                    "error": "Job metadata contains an unsafe source image filename.",
                })
                continue
            source_path = (source_root / stored_name).resolve()
            if source_root not in source_path.parents or not source_path.is_file():
                page_reports.append({
                    "pageNumber": page_number, "status": "failed",
                    "sourceFile": stored_name,
                    "error": "Source image is missing from this Job.",
                })
                continue
            try:
                orientation_overrides = payload.get("orientationOverrides", {})
                override_value = orientation_overrides.get(str(page_number)) if isinstance(orientation_overrides, dict) else None
                result = analyze_image_file(
                    source_path,
                    page_number=page_number,
                    preview_directory=preview_root,
                    max_dimension=max_dimension,
                    run_ocr=run_ocr,
                    ocr_language=ocr_language,
                    orientation_override_deg=override_value,
                )
                result["status"] = "completed"
                page_reports.append(result)
            except Exception as exc:
                page_reports.append({
                    "pageNumber": page_number,
                    "sourceFile": stored_name,
                    "status": "failed",
                    "error": (type(exc).__name__ + ": " + str(exc))[:1000],
                })

        completed = sum(1 for item in page_reports if item.get("status") == "completed")
        failed = len(page_reports) - completed
        report = {
            "schemaVersion": "local-vision-analysis/1.0",
            "jobId": canonical,
            "createdAt": datetime.now(timezone.utc).isoformat(),
            "engine": {
                "name": "OpenCV",
                "version": cv2.__version__,
                "processing": "local-only",
                "remoteRequests": 0,
            },
            "settings": {
                "maxDimension": max_dimension,
                "runOcr": run_ocr,
                "ocrLanguage": ocr_language if run_ocr else None,
            },
            "summary": {
                "pagesRequested": len(page_reports),
                "pagesAnalyzed": completed,
                "pagesFailed": failed,
                "orientationCorrectionsApplied": sum(
                    1 for item in page_reports
                    if item.get("preprocessing", {}).get("orientationDetection", {}).get("appliedToAnalysis") is True
                ),
                "orientationUncertainPages": sum(
                    1 for item in page_reports
                    if item.get("preprocessing", {}).get("orientationDetection", {}).get("status") == "uncertain"
                ),
                "orientationManualOverrides": sum(
                    1 for item in page_reports
                    if item.get("preprocessing", {}).get("orientationDetection", {}).get("status") == "manual_override"
                ),
                "lineCandidates": sum(len(item.get("lineSegments", [])) for item in page_reports),
                "junctionCandidates": sum(len(item.get("junctionCandidates", [])) for item in page_reports),
                "circularShapeCandidates": sum(len((item.get("shapeAnalysis") or {}).get("circleCandidates", [])) for item in page_reports),
                "textCandidates": sum(len((item.get("textAnalysis") or {}).get("items", [])) for item in page_reports),
                "verifiedSymbols": 0,
                "verifiedElectricalConnections": 0,
            },
            "pages": page_reports,
            "engineeringSafety": {
                "modelJsonChanged": False,
                "verifiedObjectsCreated": 0,
                "electricalConnectionsCreated": 0,
                "message": "This report contains image-analysis evidence only. It does not mark any symbol, text or connection as verified and does not modify model.json.",
            },
        }
        analysis_root.mkdir(parents=True, exist_ok=True)
        save_json_atomic(analysis_root / "analysis.json", report)
        metadata["localImageAnalysis"] = {
            "status": "completed" if completed and not failed else ("partial" if completed else "failed"),
            "createdAt": report["createdAt"],
            "pagesRequested": len(page_reports),
            "pagesAnalyzed": completed,
            "pagesFailed": failed,
            "report": "analysis/analysis.json",
        }
        write_job(folder, metadata)
        return {
            "ok": completed > 0,
            "stage": "local_image_analysis_complete" if completed and not failed else "local_image_analysis_partial",
            "jobId": canonical,
            **report["summary"],
            "processing": "local-only",
            "remoteRequests": 0,
            "modelJsonChanged": False,
            "analysisUrl": f"/v1/jobs/{canonical}/analysis",
            "message": "Image candidates are ready for review. No EPLAN symbols or electrical connections were inferred or verified.",
        }


@app.post("/v1/jobs/{job_id}/analyze", dependencies=[Depends(require_auth)])
async def analyze_job(job_id: str, request: FastAPIRequest) -> dict[str, Any]:
    """Run local CPU image analysis for source images belonging to this Job."""
    canonical = str(uuid.UUID(job_id))
    raw_body = await request.body()
    if len(raw_body) > 64 * 1024:
        raise HTTPException(status_code=413, detail="Image analysis options exceed 64 KB.")
    try:
        payload = json.loads(raw_body.decode("utf-8")) if raw_body else {}
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise HTTPException(status_code=400, detail="Image analysis options must be valid UTF-8 JSON.")
    if not isinstance(payload, dict):
        raise HTTPException(status_code=422, detail="Image analysis options must be a JSON object.")
    requested = payload.get("pages", [])
    if not isinstance(requested, list) or len(requested) > 150:
        raise HTTPException(status_code=422, detail="pages must be an array with at most 150 page numbers.")
    if any(isinstance(value, bool) or not isinstance(value, int) or not (1 <= value <= 9999) for value in requested):
        raise HTTPException(status_code=422, detail="Every pages entry must be an integer from 1 to 9999.")
    if len(set(requested)) != len(requested):
        raise HTTPException(status_code=422, detail="pages cannot contain duplicate page numbers.")
    orientation_overrides = payload.get("orientationOverrides", {})
    if not isinstance(orientation_overrides, dict) or len(orientation_overrides) > 150:
        raise HTTPException(status_code=422, detail="orientationOverrides must be an object with at most 150 page entries.")
    normalized_overrides: dict[str, int] = {}
    for page_key, rotation in orientation_overrides.items():
        if not isinstance(page_key, str) or not re.fullmatch(r"[1-9][0-9]{0,3}", page_key):
            raise HTTPException(status_code=422, detail="orientationOverrides keys must be page numbers encoded as strings from 1 to 9999.")
        if isinstance(rotation, bool) or not isinstance(rotation, int) or rotation not in (-90, 0, 90, 180):
            raise HTTPException(status_code=422, detail="orientationOverrides values must be one of -90, 0, 90, or 180.")
        normalized_overrides[page_key] = rotation
    payload["orientationOverrides"] = normalized_overrides
    result = await asyncio.to_thread(_analyze_job_images, canonical, payload)
    return result


@app.get("/v1/jobs/{job_id}/analysis", dependencies=[Depends(require_auth)])
def get_job_analysis(job_id: str) -> dict[str, Any]:
    folder = job_dir(job_id)
    report_path = folder / "analysis" / "analysis.json"
    if not report_path.is_file():
        raise HTTPException(status_code=404, detail="No local image-analysis report exists for this Job yet.")
    return json.loads(report_path.read_text(encoding="utf-8"))


@app.get("/v1/jobs/{job_id}/analysis/previews/{filename}", dependencies=[Depends(require_auth)])
def get_job_analysis_preview(job_id: str, filename: str):
    from fastapi.responses import FileResponse

    if not re.fullmatch(r"page_[0-9]{3,4}_(?:clean|overlay)\.png", filename):
        raise HTTPException(status_code=400, detail="Invalid analysis preview filename.")
    folder = job_dir(job_id)
    preview_root = (folder / "analysis" / "previews").resolve()
    preview_path = (preview_root / filename).resolve()
    if preview_root not in preview_path.parents or not preview_path.is_file():
        raise HTTPException(status_code=404, detail="Analysis preview not found.")
    return FileResponse(preview_path, media_type="image/png", headers={"Cache-Control": "no-store"})


@app.post("/v1/jobs/from-model", dependencies=[Depends(require_auth)])
async def create_job_from_model(request: FastAPIRequest) -> dict[str, Any]:
    """Create a job from an engineering model already analyzed by a vision client.

    This route is intended for a ChatGPT Action/connector: the assistant can inspect
    images attached in the conversation, then submit the reviewed JSON model without
    needing to re-upload large image binaries through the Action interface.
    sourceManifest is optional and records source filenames only; it does not claim
    that the image bytes were transferred to this local machine.
    """
    raw_body = await request.body()
    if len(raw_body) > MAX_MODEL_BYTES:
        raise HTTPException(status_code=413, detail=f"Model request exceeds {MAX_MODEL_BYTES // (1024 * 1024)} MB")
    try:
        payload = json.loads(raw_body.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise HTTPException(status_code=400, detail="Request body must be valid UTF-8 JSON")
    if not isinstance(payload, dict) or not isinstance(payload.get("model"), dict):
        raise HTTPException(status_code=422, detail="Body must contain a model JSON object")

    model = payload["model"]
    project_obj = model.get("project") if isinstance(model.get("project"), dict) else {}
    requested_name = payload.get("project_name") or project_obj.get("name") or "Image_Rebuild"
    if not isinstance(requested_name, str):
        raise HTTPException(status_code=422, detail="project_name must be a string")
    project_name = clean_name(requested_name)
    source_manifest = payload.get("sourceManifest", [])
    if not isinstance(source_manifest, list) or len(source_manifest) > 200:
        raise HTTPException(status_code=422, detail="sourceManifest must be an array with at most 200 filenames")

    images: list[dict[str, Any]] = []
    seen_names: set[str] = set()
    for index, item in enumerate(source_manifest, start=1):
        if not isinstance(item, str) or not item.strip() or len(item) > 255:
            raise HTTPException(status_code=422, detail="sourceManifest entries must be non-empty filenames (max 255 chars)")
        name = Path(item.replace("\\", "/")).name
        name_key = name.casefold()
        if (name in {"", ".", ".."} or name.endswith((".", " "))
                or any(ord(char) < 32 or char in '<>:\"/\\|?*' for char in name)
                or name_key in seen_names):
            raise HTTPException(status_code=422, detail=f"Invalid or duplicated sourceManifest filename: {item}")
        seen_names.add(name_key)
        images.append({"index": index, "originalName": name, "storedName": name,
                       "inferredPageNumber": index, "externallyReferenced": True,
                       "imageBytesUploaded": False})

    job_id = str(uuid.uuid4())
    folder = job_root() / job_id
    (folder / "source").mkdir(parents=True, exist_ok=False)
    (folder / "archives").mkdir(parents=True, exist_ok=True)
    model = dict(model)
    model["jobId"] = job_id
    save_json_atomic(folder / "model.json", model)
    now = datetime.now(timezone.utc).isoformat()
    metadata = {"jobId": job_id, "projectName": project_name, "status": "model_received",
                "createdAt": now, "updatedAt": now, "images": images, "archives": [],
                "imageCount": len(images), "totalBytes": 0, "modelReady": True,
                "validated": False, "buildStarted": False,
                "sourceMode": "chat_or_external_vision_model",
                "sourceImageBytesUploaded": False}
    write_job(folder, metadata)
    page_items = model.get("pages")
    page_count = len(page_items) if isinstance(page_items, list) else 0
    return {"ok": True, "jobId": job_id, "status": "model_received",
            "pageCount": page_count, "sourceManifestCount": len(images),
            "sourceImageBytesUploaded": False,
            "next": f"POST /v1/jobs/{job_id}/validate"}


@app.get("/v1/jobs/{job_id}", dependencies=[Depends(require_auth)])
def get_job(job_id: str) -> dict[str, Any]:
    folder = job_dir(job_id)
    return read_job(folder)

def is_retryable_project_name_collision(folder: Path) -> bool:
    """Allow a new-name retry only when EPLAN explicitly proved no output was created."""
    try:
        result = json.loads((folder / "result.json").read_text(encoding="utf-8"))
    except (OSError, ValueError, TypeError):
        return False
    if not isinstance(result, dict):
        return False
    error_text = " ".join(str(result.get(key) or "") for key in ("error", "detail"))
    if (
        result.get("ok") is not False
        or result.get("stage") != "build_result_verification_failed"
        or result.get("partialProjectMayExist") is not False
        or result.get("instruction") != "No output project was created."
        or "target EPLAN project already exists" not in error_text
    ):
        return False
    zero_count_fields = (
        "pagesCreatedBeforeFailure",
        "sourcePageImagesCreatedBeforeFailure",
        "nativeSymbolsCreatedBeforeFailure",
        "textObjectsCreatedBeforeFailure",
        "graphicalLineSegmentsCreatedBeforeFailure",
        "electricalConnectionsCreatedBeforeFailure",
    )
    return all(
        isinstance(result.get(key, 0), int)
        and not isinstance(result.get(key, 0), bool)
        and result.get(key, 0) == 0
        for key in zero_count_fields
    )


@app.get("/v1/latest-job", dependencies=[Depends(require_auth)])
def get_latest_job() -> dict[str, Any]:
    """Restore the latest image job, including a narrowly safe name-collision retry."""
    candidates: list[tuple[float, dict[str, Any]]] = []
    for metadata_path in job_root().glob("*/job.json"):
        try:
            metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
            if not isinstance(metadata, dict) or not metadata.get("jobId") or not metadata.get("images"):
                continue
            retryable_collision = (
                metadata.get("buildStarted") is True
                and is_retryable_project_name_collision(metadata_path.parent)
            )
            if metadata.get("buildStarted") is True and not retryable_collision:
                continue
            if retryable_collision:
                metadata["retryableBuildFailure"] = True
            candidates.append((metadata_path.stat().st_mtime, metadata))
        except (OSError, ValueError, TypeError):
            continue
    if not candidates:
        return {"ok": False, "found": False}
    candidates.sort(key=lambda item: item[0], reverse=True)
    result = dict(candidates[0][1])
    result["ok"] = True
    result["found"] = True
    return result


@app.post("/v1/jobs/{job_id}/reference-model", dependencies=[Depends(require_auth)])
async def create_reference_model(job_id: str, request: FastAPIRequest) -> dict[str, Any]:
    """Create an image-reference-only model: each source scan is placed on its own EPLAN page."""
    canonical = str(uuid.UUID(job_id))
    raw_body = await request.body()
    if len(raw_body) > 64 * 1024:
        raise HTTPException(status_code=413, detail="Reference model request is too large")
    try:
        payload = json.loads(raw_body.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise HTTPException(status_code=400, detail="Request body must be valid UTF-8 JSON")
    if not isinstance(payload, dict):
        raise HTTPException(status_code=422, detail="Body must be a JSON object")

    project_name_value = payload.get("project_name") or "Image_Rebuild"
    template_path = payload.get("templatePath")
    if not isinstance(project_name_value, str):
        raise HTTPException(status_code=422, detail="project_name must be a string")
    if not isinstance(template_path, str) or not template_path.strip():
        raise HTTPException(status_code=422, detail="Select an EPLAN .ept template first")
    project_name = clean_name(project_name_value)

    with job_lock(canonical):
        folder = job_dir(canonical)
        metadata = read_job(folder)
        retryable_collision = (
            metadata.get("buildStarted") is True
            and is_retryable_project_name_collision(folder)
        )
        if metadata.get("buildStarted") is True and not retryable_collision:
            raise HTTPException(status_code=409, detail="This Job already entered a build attempt that may have created output; automatic retry is blocked.")
        if retryable_collision and project_name.casefold() == str(metadata.get("projectName") or "").casefold():
            raise HTTPException(status_code=409, detail="The previous EPLAN project name already exists. Enter a different project name before retrying this Job.")
        images = metadata.get("images")
        if not isinstance(images, list) or not (1 <= len(images) <= 150):
            raise HTTPException(status_code=422, detail="The Job must contain between 1 and 150 source images")

        caps = capabilities()
        valid_templates = {
            str(item.get("path", ""))
            for item in caps.get("templates", [])
            if isinstance(item, dict) and item.get("path")
        }
        if template_path not in valid_templates:
            raise HTTPException(status_code=422, detail="templatePath must exactly match a template returned by the connected EPLAN 2022 installation")

        source_root = (folder / "source").resolve()
        page_items: list[dict[str, Any]] = []
        proposed_numbers: list[int] = []
        for index, image_item in enumerate(images, start=1):
            if not isinstance(image_item, dict):
                raise HTTPException(status_code=422, detail=f"Invalid image metadata at index {index}")
            stored_name = image_item.get("storedName")
            if not isinstance(stored_name, str) or Path(stored_name).name != stored_name or stored_name in {"", ".", ".."}:
                raise HTTPException(status_code=422, detail=f"Unsafe stored image name at index {index}")
            source_path = (source_root / stored_name).resolve()
            if source_root not in source_path.parents or not source_path.is_file():
                raise HTTPException(status_code=422, detail=f"Source image is missing from this Job: {stored_name}")
            width = image_item.get("width")
            height = image_item.get("height")
            if isinstance(width, bool) or not isinstance(width, int) or width <= 0:
                raise HTTPException(status_code=422, detail=f"Invalid source image width: {stored_name}")
            if isinstance(height, bool) or not isinstance(height, int) or height <= 0:
                raise HTTPException(status_code=422, detail=f"Invalid source image height: {stored_name}")
            inferred = image_item.get("inferredPageNumber")
            proposed_numbers.append(inferred if isinstance(inferred, int) and not isinstance(inferred, bool) and inferred > 0 else index)
            page_items.append({
                "pageNumber": 0,
                "documentType": "Circuit",
                "description": str(image_item.get("originalName") or f"Page {index}")[:1024],
                "sourceFile": stored_name,
                "sourceImageOnly": True,
                "sourceWidthPx": width,
                "sourceHeightPx": height,
                "symbols": [],
                "texts": [],
                "graphicsLines": [],
                "connections": [],
            })

        if len(set(proposed_numbers)) != len(proposed_numbers):
            proposed_numbers = list(range(1, len(page_items) + 1))
        for page, page_number in zip(page_items, proposed_numbers):
            page["pageNumber"] = page_number

        if retryable_collision:
            previous_result_path = folder / "result.json"
            previous_result = json.loads(previous_result_path.read_text(encoding="utf-8"))
            attempts_folder = folder / "attempts"
            attempts_folder.mkdir(parents=True, exist_ok=True)
            attempt_stamp = datetime.now(timezone.utc).strftime("%Y%m%d_%H%M%S_%f")
            save_json_atomic(attempts_folder / f"build_failure_{attempt_stamp}.json", previous_result)
            previous_result_path.unlink(missing_ok=True)
            (folder / "validation.json").unlink(missing_ok=True)
            metadata["buildStarted"] = False
            metadata.pop("retryableBuildFailure", None)

        model = {
            "schemaVersion": "1.0",
            "jobId": canonical,
            "project": {"name": project_name, "templatePath": template_path},
            "pages": page_items,
        }
        save_json_atomic(folder / "model.json", model)
        metadata["projectName"] = project_name
        metadata["modelReady"] = True
        metadata["validated"] = False
        metadata["status"] = "reference_model_created"
        metadata["updatedAt"] = datetime.now(timezone.utc).isoformat()
        write_job(folder, metadata)

    return {
        "ok": True,
        "jobId": canonical,
        "retriedAfterSafeNameCollision": retryable_collision,
        "mode": "source_image_reference",
        "projectName": project_name,
        "pageCount": len(page_items),
        "sourceImagesPlacedAsPageObjects": len(page_items),
        "nativeSymbolsCreated": 0,
        "electricalConnectionsCreated": 0,
        "message": "A scan-reference model has been prepared. Original images will be placed on individual EPLAN pages; this does not claim vectorized symbols or native electrical wiring.",
    }


@app.put("/v1/jobs/{job_id}/model", dependencies=[Depends(require_auth)])
async def put_model(job_id: str, request: FastAPIRequest) -> dict[str, Any]:
    canonical = str(uuid.UUID(job_id))
    raw_body = await request.body()
    if len(raw_body) > MAX_MODEL_BYTES:
        raise HTTPException(status_code=413, detail=f"Model exceeds {MAX_MODEL_BYTES // (1024 * 1024)} MB")
    try:
        model = json.loads(raw_body.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise HTTPException(status_code=400, detail="Request body must be valid UTF-8 JSON")
    if not isinstance(model, dict):
        raise HTTPException(status_code=422, detail="Model must be a JSON object")
    # The API stamps its workspace job id and image provenance; it does not change engineering values.
    model["jobId"] = canonical
    with job_lock(canonical):
        folder = job_dir(canonical)
        meta = read_job(folder)
        if meta.get("buildStarted"):
            raise HTTPException(status_code=409, detail="The model cannot be changed after a build attempt has started. Create a new job.")
        save_json_atomic(folder / "model.json", model)
        meta["modelReady"] = True
        meta["validated"] = False
        meta["status"] = "model_received"
        write_job(folder, meta)
    pages = model.get("pages")
    return {"ok": True, "jobId": canonical, "status": "model_received", "pageCount": len(pages) if isinstance(pages, list) else 0}


@app.get("/v1/jobs/{job_id}/model", dependencies=[Depends(require_auth)])
def get_model(job_id: str) -> dict[str, Any]:
    folder = job_dir(job_id)
    model_path = folder / "model.json"
    if not model_path.exists():
        raise HTTPException(status_code=404, detail="No model has been uploaded for this job")
    return json.loads(model_path.read_text(encoding="utf-8"))


@app.post("/v1/jobs/{job_id}/validate", dependencies=[Depends(require_auth)])
def validate_job(job_id: str) -> dict[str, Any]:
    canonical = str(uuid.UUID(job_id))
    with job_lock(canonical):
        folder = job_dir(canonical)
        model_path = folder / "model.json"
        if not model_path.exists():
            raise HTTPException(status_code=409, detail="Upload the reviewed engineering model first")
        model = json.loads(model_path.read_text(encoding="utf-8"))
        meta = read_job(folder)
        if meta.get("buildStarted"):
            raise HTTPException(status_code=409, detail="This job has already entered the build stage and cannot be revalidated")
        meta["validated"] = False
        meta["status"] = "validating"
        write_job(folder, meta)
        image_files = set()
        for item in meta.get("images", []):
            if isinstance(item, dict):
                for key in ("storedName", "originalName"):
                    value = item.get(key)
                    if isinstance(value, str):
                        image_files.add(value)
        local_errors = validate_model_local(model, image_files)
        if local_errors:
            report = {"ok": False, "stage": "api_model_validation", "errors": local_errors,
                      "message": "The model is incomplete or contains unverified items. EPLAN was not called."}
            save_json_atomic(folder / "validation.json", report)
            meta["validated"] = False
            meta["status"] = "validation_failed"
            write_job(folder, meta)
            return report
        try:
            caps = capabilities()
            templates = [str(x.get("path", "")) for x in caps.get("templates", []) if isinstance(x, dict)]
            selected = str((model.get("project") or {}).get("templatePath", ""))
            if selected not in templates:
                report = {"ok": False, "stage": "api_template_validation", "errors": ["project.templatePath must exactly match a template returned by EPLAN /v1/eplan/capabilities"],
                          "templatesReturnedByEplan": templates}
                save_json_atomic(folder / "validation.json", report)
                meta["validated"] = False
                meta["status"] = "validation_failed"
                write_job(folder, meta)
                return report
            result = bridge_request("POST", "/image-project/validate", {"jobId": canonical}, timeout=90)
            save_json_atomic(folder / "validation.json", result)
            meta["validated"] = result.get("ok") is True and result.get("stage") == "eplan_validation"
            meta["status"] = "validated" if meta["validated"] else "validation_failed"
            write_job(folder, meta)
            return result
        except Exception:
            meta["validated"] = False
            meta["status"] = "validation_failed"
            write_job(folder, meta)
            raise


@app.post("/v1/jobs/{job_id}/build", dependencies=[Depends(require_auth)])
def build_job(job_id: str) -> dict[str, Any]:
    canonical = str(uuid.UUID(job_id))
    with job_lock(canonical):
        folder = job_dir(canonical)
        meta = read_job(folder)
        if not meta.get("validated"):
            raise HTTPException(status_code=409, detail="This job has not passed both API and EPLAN-side validation")
        if meta.get("buildStarted"):
            raise HTTPException(status_code=409, detail="A build attempt has already started for this job. Inspect result.json and the EPLAN output before creating a new job; automatic retry is blocked to prevent duplicate/partial projects.")
        meta["buildStarted"] = True
        meta["status"] = "building"
        write_job(folder, meta)
        try:
            result = bridge_request("POST", "/image-project/build", {"jobId": canonical}, timeout=650)
            link_value = result.get("projectLinkPath") if isinstance(result, dict) else None
            db_value = result.get("projectDatabasePath") if isinstance(result, dict) else None
            result_ok = result.get("ok") is True and result.get("stage") == "build_complete"
            artifacts_ok = isinstance(link_value, str) and link_value.lower().endswith(".elk") and isinstance(db_value, str) and db_value.lower().endswith(".edb")
            if result_ok and artifacts_ok:
                link_path = Path(link_value)
                db_path = Path(db_value)
                artifacts_ok = link_path.is_file() and link_path.stat().st_size > 0 and db_path.is_dir()
            if not result_ok or not artifacts_ok:
                result = dict(result) if isinstance(result, dict) else {"rawResult": str(result)}
                result["ok"] = False
                result["stage"] = "build_result_verification_failed"
                result["error"] = result.get("error") or "Bridge/Add-in did not provide verifiable .elk and .edb artifacts. The job will not be retried automatically."
            save_json_atomic(folder / "result.json", result)
            meta["status"] = "build_complete" if result.get("ok") is True and result.get("stage") == "build_complete" else "build_failed"
            meta["result"] = result
            write_job(folder, meta)
            return result
        except Exception:
            meta["status"] = "build_failed"
            write_job(folder, meta)
            raise


@app.get("/v1/jobs/{job_id}/result", dependencies=[Depends(require_auth)])
def get_result(job_id: str) -> dict[str, Any]:
    folder = job_dir(job_id)
    path = folder / "result.json"
    if not path.exists():
        raise HTTPException(status_code=404, detail="No EPLAN build result exists yet")
    return json.loads(path.read_text(encoding="utf-8"))


@app.get("/v1/jobs/{job_id}/bundle", dependencies=[Depends(require_auth)])
def download_bundle(job_id: str):
    from fastapi.responses import FileResponse
    folder = job_dir(job_id)
    archive = folder / (job_id + "_job_bundle.zip")
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as zf:
        for path in folder.rglob("*"):
            if path.is_file() and path != archive:
                zf.write(path, path.relative_to(folder))
    return FileResponse(archive, filename=archive.name, media_type="application/zip")
