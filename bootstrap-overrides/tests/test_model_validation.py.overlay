import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "api"))

from app.main import validate_model_local  # noqa: E402


def base_model():
    return {
        "schemaVersion": "1.0",
        "project": {"name": "Unit_Test_Project", "templatePath": r"C:\EPLAN\Templates\IEC.ept"},
        "pages": [
            {
                "pageNumber": 1,
                "documentType": "Circuit",
                "sourceFile": "page_001.png",
                "symbols": [
                    {
                        "library": "IEC_symbol", "symbol": "M3", "variant": 0,
                        "deviceTag": "-2M4", "xMm": 10.0, "yMm": 20.0,
                        "confidence": 0.97, "verified": True,
                    }
                ],
                "texts": [
                    {"text": "MOTOR", "xMm": 10.0, "yMm": 30.0, "heightMm": 2.5, "verified": True}
                ],
                "graphicsLines": [],
                "connections": [],
            }
        ],
    }


def test_valid_reviewed_model_passes_local_validation():
    assert validate_model_local(base_model(), {"page_001.png"}) == []




def test_empty_draft_page_is_blocked_from_creating_a_blank_elk():
    model = base_model()
    model["pages"][0]["symbols"] = []
    model["pages"][0]["texts"] = []
    model["pages"][0]["graphicsLines"] = []
    errors = validate_model_local(model, {"page_001.png"})
    assert any("no analyzed drawing objects" in error for error in errors)


def test_source_image_only_reference_page_passes_without_fake_vector_objects():
    model = base_model()
    page = model["pages"][0]
    page["symbols"] = []
    page["texts"] = []
    page["graphicsLines"] = []
    page["sourceImageOnly"] = True
    page["sourceWidthPx"] = 1280
    page["sourceHeightPx"] = 960
    assert validate_model_local(model, {"page_001.png"}) == []


def test_source_image_only_page_requires_real_source_and_pixel_dimensions():
    model = base_model()
    page = model["pages"][0]
    page["symbols"] = []
    page["texts"] = []
    page["graphicsLines"] = []
    page["sourceImageOnly"] = True
    page["sourceWidthPx"] = 0
    page["sourceHeightPx"] = 960
    errors = validate_model_local(model, set())
    assert any("sourceFile" in item for item in errors)
    assert any("sourceWidthPx" in item for item in errors)


def test_source_image_only_page_cannot_claim_vector_objects():
    model = base_model()
    page = model["pages"][0]
    page["sourceImageOnly"] = True
    page["sourceWidthPx"] = 1280
    page["sourceHeightPx"] = 960
    errors = validate_model_local(model, {"page_001.png"})
    assert any("sourceImageOnly pages cannot contain vector objects or electrical connections" in item for item in errors)


def test_reference_model_endpoint_creates_source_image_pages_and_restores_latest_job(tmp_path, monkeypatch):
    import json
    import uuid
    from fastapi.testclient import TestClient
    from app import main as api

    workspace = tmp_path / "workspace"
    config_path = tmp_path / "api_config.json"
    template = tmp_path / "GB_tpl001.ept"
    template.write_bytes(b"test template")
    config_path.write_text(json.dumps({
        "api_token": "R" * 64,
        "bridge_config_path": str(tmp_path / "bridge.config.json"),
        "workspace_root": str(workspace),
    }), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)

    job_id = str(uuid.uuid4())
    job_folder = workspace / "jobs" / job_id
    source_folder = job_folder / "source"
    source_folder.mkdir(parents=True)
    (job_folder / "archives").mkdir()
    (source_folder / "page_001.jpg").write_bytes(b"fake-jpeg-one")
    (source_folder / "page_002.jpg").write_bytes(b"fake-jpeg-two")
    now = "2026-12-03T00:00:00+00:00"
    meta = {
        "jobId": job_id, "projectName": "project123", "status": "images_received",
        "createdAt": now, "updatedAt": now, "imageCount": 2, "totalBytes": 24,
        "modelReady": False, "validated": False, "buildStarted": False,
        "images": [
            {"index": 1, "originalName": "photo_1.jpg", "storedName": "page_001.jpg", "inferredPageNumber": 1, "width": 1280, "height": 960},
            {"index": 2, "originalName": "photo_2.jpg", "storedName": "page_002.jpg", "inferredPageNumber": 2, "width": 960, "height": 1280},
        ],
        "archives": [],
    }
    (job_folder / "job.json").write_text(json.dumps(meta), encoding="utf-8")

    calls = []
    def fake_bridge_request(method, path, payload=None, timeout=30):
        calls.append((method, path, payload))
        if method == "GET" and path == "/image-project/capabilities":
            return {"ok": True, "templates": [{"name": "GB_tpl001", "path": str(template)}]}
        if method == "POST" and path == "/image-project/validate":
            return {"ok": True, "stage": "eplan_validation", "pageCount": 2}
        raise AssertionError("Unexpected Bridge call: " + method + " " + path)
    monkeypatch.setattr(api, "bridge_request", fake_bridge_request)

    client = TestClient(api.app)
    headers = {"Authorization": "Bearer " + "R" * 64}
    prepared = client.post(
        f"/v1/jobs/{job_id}/reference-model",
        headers=headers,
        json={"project_name": "project123", "templatePath": str(template)},
    )
    assert prepared.status_code == 200, prepared.text
    result = prepared.json()
    assert result["mode"] == "source_image_reference"
    assert result["pageCount"] == 2

    model = client.get(f"/v1/jobs/{job_id}/model", headers=headers).json()
    assert [page["pageNumber"] for page in model["pages"]] == [1, 2]
    assert all(page["sourceImageOnly"] is True for page in model["pages"])
    assert model["pages"][0]["sourceWidthPx"] == 1280
    assert model["pages"][1]["sourceHeightPx"] == 1280
    assert all(page["symbols"] == [] and page["texts"] == [] and page["graphicsLines"] == [] for page in model["pages"])

    latest = client.get("/v1/latest-job", headers=headers)
    assert latest.status_code == 200
    assert latest.json()["jobId"] == job_id

    validation = client.post(f"/v1/jobs/{job_id}/validate", headers=headers)
    assert validation.status_code == 200, validation.text
    assert validation.json()["ok"] is True
    assert any(call[1] == "/image-project/validate" for call in calls)


def test_unverified_symbol_is_blocked():
    model = base_model()
    model["pages"][0]["symbols"][0]["verified"] = False
    errors = validate_model_local(model, {"page_001.png"})
    assert any("not marked verified" in error for error in errors)


def test_unknown_source_image_is_blocked():
    model = base_model()
    model["pages"][0]["sourceFile"] = "not_uploaded.png"
    errors = validate_model_local(model, {"page_001.png"})
    assert any("does not belong to this job" in error for error in errors)


def test_legacy_text_endpoint_format_is_rejected_for_native_connections():
    model = base_model()
    model["pages"][0]["connections"] = [{"id": "wire-1", "from": "-Q1:1", "to": "-M1:U1", "confidence": 0.99, "verified": True}]
    errors = validate_model_local(model, {"page_001.png"})
    assert any("from endpoint must be an object" in error for error in errors)
    assert any("to endpoint must be an object" in error for error in errors)


def test_duplicate_page_numbers_are_blocked():
    model = base_model()
    model["pages"].append(dict(model["pages"][0]))
    errors = validate_model_local(model, {"page_001.png"})
    assert any("duplicated" in error for error in errors)


def test_verified_native_pin_connection_model_is_accepted():
    model = native_connection_model()
    assert validate_model_local(model, {"page_001.png"}) == []


def test_zip_photo_files_are_naturally_sorted_and_page_number_inferred(tmp_path, monkeypatch):
    import io
    import json
    import zipfile

    from fastapi.testclient import TestClient
    from PIL import Image

    from app import main as api

    workspace = tmp_path / "workspace"
    config_path = tmp_path / "api_config.json"
    config_path.write_text(json.dumps({
        "api_token": "T" * 64,
        "bridge_config_path": str(tmp_path / "bridge.config.json"),
        "workspace_root": str(workspace),
    }), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)

    archive = io.BytesIO()
    # Deliberately reproduce the source ZIP's lexicographic order: photo_10, photo_1, photo_2.
    names = [f"photo_{n:02d}_2026.jpg" for n in range(1, 47)]
    names.sort()
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as zf:
        for name in names:
            image_buffer = io.BytesIO()
            Image.new("RGB", (8, 8), (255, 255, 255)).save(image_buffer, format="JPEG")
            zf.writestr("eplan/" + name, image_buffer.getvalue())

    client = TestClient(api.app)
    response = client.post(
        "/v1/jobs",
        headers={"Authorization": "Bearer " + "T" * 64},
        data={"project_name": "Test_46_Drawings"},
        files={"files": ("eplan.zip", archive.getvalue(), "application/zip")},
    )
    assert response.status_code == 200, response.text
    job_id = response.json()["jobId"]
    metadata = json.loads((workspace / "jobs" / job_id / "job.json").read_text(encoding="utf-8"))
    pages = metadata["images"]
    assert len(pages) == 46
    assert [item["inferredPageNumber"] for item in pages] == list(range(1, 47))
    assert pages[0]["originalName"].startswith("photo_01")
    assert pages[-1]["originalName"].startswith("photo_46")


def test_api_config_accepts_utf8_bom(tmp_path, monkeypatch):
    import json
    from app import main as api

    config_path = tmp_path / "api_config.json"
    config_path.write_text(json.dumps({
        "api_token": "A" * 64,
        "bridge_config_path": "C:/Bridge/bridge.config.json",
        "workspace_root": "C:/Workspace",
    }), encoding="utf-8-sig")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)
    assert api.load_config()["api_token"] == "A" * 64


def test_job_model_validate_build_flow_with_mocked_eplan_bridge(tmp_path, monkeypatch):
    import io
    import json

    from fastapi.testclient import TestClient
    from PIL import Image

    from app import main as api

    workspace = tmp_path / "workspace"
    config_path = tmp_path / "api_config.json"
    config_path.write_text(json.dumps({
        "api_token": "Z" * 64,
        "bridge_config_path": str(tmp_path / "bridge.config.json"),
        "workspace_root": str(workspace),
    }), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)

    template = str(tmp_path / "IEC_Template.ept")
    Path(template).write_text("mock template file", encoding="utf-8")

    calls = []
    out_dir = tmp_path / "eplan-output"
    out_dir.mkdir()
    elk_path = out_dir / "Test.elk"
    elk_path.write_text("mock-link", encoding="utf-8")
    edb_path = out_dir / "Test.edb"
    edb_path.mkdir()
    def fake_bridge_request(method, path, payload=None, timeout=30):
        calls.append((method, path, payload))
        if method == "GET" and path == "/image-project/capabilities":
            return {"ok": True, "apiGeneration": "2.9", "templates": [{"path": template}]}
        if method == "POST" and path == "/image-project/validate":
            return {"ok": True, "stage": "eplan_validation", "pageCount": 1}
        if method == "POST" and path == "/image-project/build":
            return {"ok": True, "stage": "build_complete", "projectLinkPath": str(elk_path), "projectDatabasePath": str(edb_path)}
        raise AssertionError("Unexpected Bridge call: " + method + " " + path)

    monkeypatch.setattr(api, "bridge_request", fake_bridge_request)
    client = TestClient(api.app)
    headers = {"Authorization": "Bearer " + "Z" * 64}

    image_buffer = io.BytesIO()
    Image.new("RGB", (16, 16), (240, 240, 240)).save(image_buffer, format="PNG")
    created = client.post(
        "/v1/jobs",
        headers=headers,
        data={"project_name": "Native_EPLAN_Test"},
        files=[("files", ("page_001.png", image_buffer.getvalue(), "image/png"))],
    )
    assert created.status_code == 200, created.text
    job_id = created.json()["jobId"]

    model = base_model()
    model["project"]["templatePath"] = template
    model["pages"][0]["sourceFile"] = "page_001.png"  # Stored filename is supported too.
    uploaded_model = client.put(f"/v1/jobs/{job_id}/model", headers=headers, json=model)
    assert uploaded_model.status_code == 200, uploaded_model.text

    validation = client.post(f"/v1/jobs/{job_id}/validate", headers=headers)
    assert validation.status_code == 200, validation.text
    assert validation.json()["ok"] is True

    build = client.post(f"/v1/jobs/{job_id}/build", headers=headers)
    assert build.status_code == 200, build.text
    assert build.json()["projectLinkPath"].endswith(".elk")
    result = client.get(f"/v1/jobs/{job_id}/result", headers=headers)
    assert result.status_code == 200
    assert result.json()["projectDatabasePath"].endswith(".edb")
    second_build = client.post(f"/v1/jobs/{job_id}/build", headers=headers)
    assert second_build.status_code == 409
    assert any(call[1] == "/image-project/validate" for call in calls)
    assert any(call[1] == "/image-project/build" for call in calls)


def test_chatgpt_model_only_job_can_be_created_validated_and_built(tmp_path, monkeypatch):
    import json
    from fastapi.testclient import TestClient
    from app import main as api

    workspace = tmp_path / "workspace"
    config_path = tmp_path / "api_config.json"
    config_path.write_text(json.dumps({
        "api_token": "M" * 64,
        "bridge_config_path": str(tmp_path / "bridge.config.json"),
        "workspace_root": str(workspace),
    }), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)

    template = str(tmp_path / "IEC_Template.ept")
    Path(template).write_text("mock template file", encoding="utf-8")
    calls = []
    out_dir = tmp_path / "eplan-output"
    out_dir.mkdir()
    elk_path = out_dir / "From_ChatGPT.elk"
    elk_path.write_text("mock-link", encoding="utf-8")
    edb_path = out_dir / "From_ChatGPT.edb"
    edb_path.mkdir()

    def fake_bridge_request(method, path, payload=None, timeout=30):
        calls.append((method, path, payload))
        if method == "GET" and path == "/image-project/capabilities":
            return {"ok": True, "apiGeneration": "2.9", "templates": [{"path": template}]}
        if method == "POST" and path == "/image-project/validate":
            return {"ok": True, "stage": "eplan_validation", "pageCount": 1}
        if method == "POST" and path == "/image-project/build":
            return {"ok": True, "stage": "build_complete", "projectLinkPath": str(elk_path), "projectDatabasePath": str(edb_path)}
        raise AssertionError("Unexpected Bridge call: " + method + " " + path)

    monkeypatch.setattr(api, "bridge_request", fake_bridge_request)
    client = TestClient(api.app)
    headers = {"Authorization": "Bearer " + "M" * 64}
    model = base_model()
    model["project"]["name"] = "From_ChatGPT"
    model["project"]["templatePath"] = template
    model["pages"][0]["sourceFile"] = "photo_1_reference.jpg"

    created = client.post("/v1/jobs/from-model", headers=headers, json={
        "project_name": "From_ChatGPT",
        "sourceManifest": ["photo_1_reference.jpg"],
        "model": model,
    })
    assert created.status_code == 200, created.text
    job_id = created.json()["jobId"]
    meta = client.get(f"/v1/jobs/{job_id}", headers=headers).json()
    assert meta["sourceImageBytesUploaded"] is False
    assert meta["images"][0]["storedName"] == "photo_1_reference.jpg"

    validation = client.post(f"/v1/jobs/{job_id}/validate", headers=headers)
    assert validation.status_code == 200, validation.text
    assert validation.json()["ok"] is True
    build = client.post(f"/v1/jobs/{job_id}/build", headers=headers)
    assert build.status_code == 200, build.text
    assert build.json()["projectLinkPath"].endswith(".elk")
    assert any(call[1] == "/image-project/build" for call in calls)


def test_local_camera_control_panel_is_served_without_api_token():
    from fastapi.testclient import TestClient
    from app.main import app

    response = TestClient(app).get("/")
    assert response.status_code == 200
    assert "text/html" in response.headers.get("content-type", "")
    assert "lang=\"fa\"" in response.text
    assert "getUserMedia" in response.text
    assert "EPLAN P8" in response.text


def test_control_panel_supports_windows_folder_selection_and_natural_order():
    from app.main import WEB_UI_PATH
    html = WEB_UI_PATH.read_text(encoding="utf-8")
    assert 'id="folderPicker" type="file" webkitdirectory directory multiple' in html
    assert "new Intl.Collator(undefined, {numeric:true" in html
    assert 'id="clearFiles"' in html


def test_symbol_pin_ui_exposes_raw_api_response_when_verification_fails():
    from app.main import WEB_UI_PATH

    html = WEB_UI_PATH.read_text(encoding="utf-8")
    assert "responseIsObject:" in html
    assert "checks.stage" in html
    assert "checks.readOnly" in html
    assert "received: responseData" in html
    assert "responseData.symbolPinCatalog" in html
    assert "جزئیات پاسخ دریافتی" in html
    assert "گزارش نقاط اتصال سمبل از EPLAN تأیید نشد." in html


def test_malformed_page_arrays_are_reported_as_validation_errors():
    model = base_model()
    model["pages"][0]["symbols"] = 7
    errors = validate_model_local(model, {"page_001.png"})
    assert any("symbols must be an array" in error for error in errors)


def test_local_health_and_folder_selection_control_panel_are_served():
    from fastapi.testclient import TestClient
    from app import main as api

    client = TestClient(api.app)
    health = client.get("/health")
    assert health.status_code == 200
    assert health.json()["service"] == "EPLAN Image-to-Project API"

    panel = client.get("/")
    assert panel.status_code == 200
    assert "webkitdirectory" in panel.text
    assert "folderPicker" in panel.text
    assert "buildProject" in panel.text


def test_authenticated_api_rejects_missing_token():
    from fastapi.testclient import TestClient
    from app import main as api

    client = TestClient(api.app)
    response = client.get("/v1/eplan/capabilities")
    assert response.status_code == 401



def test_original_uploaded_filename_is_valid_source_file():
    model = base_model()
    model["pages"][0]["sourceFile"] = "motor_page_1.jpg"
    assert validate_model_local(model, {"page_001.jpg", "motor_page_1.jpg"}) == []


def test_missing_document_type_is_rejected_consistently_with_addin():
    model = base_model()
    model["pages"][0].pop("documentType")
    errors = validate_model_local(model, {"page_001.png"})
    assert any("documentType must explicitly be Circuit" in error for error in errors)


def test_boolean_or_string_coordinates_are_rejected():
    for value in (True, "12.5"):
        model = base_model()
        model["pages"][0]["symbols"][0]["xMm"] = value
        assert any("invalid xMm/yMm" in item for item in validate_model_local(model, {"page_001.png"}))


def test_visible_name_and_page_description_have_string_limits():
    model = base_model()
    model["pages"][0]["symbols"][0]["visibleName"] = "M" * 256
    model["pages"][0]["description"] = "D" * 1025
    errors = validate_model_local(model, {"page_001.png"})
    assert any("visibleName must be a string" in item for item in errors)
    assert any("description must be a string" in item for item in errors)


def test_api_loopback_bridge_url_rejects_non_loopback_and_path(monkeypatch, tmp_path):
    import json
    import pytest
    from fastapi import HTTPException
    from app import main as api

    config_path = tmp_path / "api_config.json"
    bridge_path = tmp_path / "bridge.json"
    bridge_path.write_text(json.dumps({"token": "B" * 64}), encoding="utf-8")
    config_path.write_text(json.dumps({"api_token":"A"*64,"bridge_config_path":str(bridge_path),"workspace_root":str(tmp_path),"bridge_url":"http://example.com:8765"}), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)
    with pytest.raises(HTTPException) as exc:
        api.bridge_request("GET", "/health")
    assert exc.value.status_code == 503

    config_data = json.loads(config_path.read_text(encoding="utf-8"))
    config_data["bridge_url"] = "http://127.0.0.1:8765/untrusted-prefix"
    config_path.write_text(json.dumps(config_data), encoding="utf-8")
    with pytest.raises(HTTPException) as exc2:
        api.bridge_request("GET", "/health")
    assert exc2.value.status_code == 503


def test_api_rejects_short_api_token_configuration(tmp_path, monkeypatch):
    import json
    from fastapi.testclient import TestClient
    from app import main as api

    config_path = tmp_path / "api_config.json"
    config_path.write_text(json.dumps({"api_token":"short","bridge_config_path":"x","workspace_root":str(tmp_path)}), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)
    response = TestClient(api.app).get("/v1/eplan/capabilities", headers={"Authorization":"Bearer short"})
    assert response.status_code == 503


def test_build_result_requires_real_elk_file_and_edb_directory(tmp_path, monkeypatch):
    import json
    from fastapi.testclient import TestClient
    from app import main as api

    workspace = tmp_path / "workspace"
    cfg = tmp_path / "api_config.json"
    cfg.write_text(json.dumps({"api_token":"X"*64,"bridge_config_path":str(tmp_path / "bridge.json"),"workspace_root":str(workspace)}),encoding="utf-8")
    monkeypatch.setattr(api,"CONFIG_PATH",cfg)
    template = tmp_path / "mock.ept"
    template.write_text("mock",encoding="utf-8")
    bad_elk = tmp_path / "missing.elk"
    bad_edb = tmp_path / "missing.edb"
    def fake_bridge(method,path,payload=None,timeout=30):
        if method == "GET": return {"ok":True,"templates":[{"path":str(template)}]}
        if path.endswith("/validate"): return {"ok":True,"stage":"eplan_validation"}
        return {"ok":True,"stage":"build_complete","projectLinkPath":str(bad_elk),"projectDatabasePath":str(bad_edb)}
    monkeypatch.setattr(api,"bridge_request",fake_bridge)
    client=TestClient(api.app); hdr={"Authorization":"Bearer "+"X"*64}
    image=__import__('io').BytesIO()
    from PIL import Image
    Image.new("RGB",(8,8)).save(image,format="PNG")
    created=client.post("/v1/jobs",headers=hdr,data={"project_name":"MissingArtifacts"},files=[("files",("p.png",image.getvalue(),"image/png"))])
    jid=created.json()["jobId"]
    model=base_model(); model["project"]["templatePath"]=str(template)
    assert client.put(f"/v1/jobs/{jid}/model",headers=hdr,json=model).status_code==200
    assert client.post(f"/v1/jobs/{jid}/validate",headers=hdr).status_code==200
    built=client.post(f"/v1/jobs/{jid}/build",headers=hdr)
    assert built.status_code==200
    assert built.json()["ok"] is False
    assert built.json()["stage"]=="build_result_verification_failed"
    assert client.post(f"/v1/jobs/{jid}/build",headers=hdr).status_code==409


def test_chatgpt_project_name_must_be_string(tmp_path, monkeypatch):
    import json
    from fastapi.testclient import TestClient
    from app import main as api

    cfg=tmp_path/"api_config.json"
    cfg.write_text(json.dumps({"api_token":"Y"*64,"bridge_config_path":str(tmp_path/"bridge.json"),"workspace_root":str(tmp_path/"ws")}),encoding="utf-8")
    monkeypatch.setattr(api,"CONFIG_PATH",cfg)
    client=TestClient(api.app)
    response=client.post("/v1/jobs/from-model",headers={"Authorization":"Bearer "+"Y"*64},json={"project_name":123,"model":base_model()})
    assert response.status_code==422


def test_model_schema_accepts_the_sample_contract_and_blocks_native_connections():
    import json
    import pytest
    import jsonschema

    from app.main import PACKAGE_DIR
    schema = json.loads((PACKAGE_DIR / "api" / "samples" / "model.schema.json").read_text(encoding="utf-8"))
    model = base_model()
    jsonschema.Draft202012Validator.check_schema(schema)
    jsonschema.validate(model, schema)
    connected = base_model()
    connected["pages"][0]["symbols"][0]["id"] = "motor-a"
    second_symbol = dict(connected["pages"][0]["symbols"][0])
    second_symbol.update({"id": "motor-b", "deviceTag": "-2M5", "xMm": 45.0})
    connected["pages"][0]["symbols"].append(second_symbol)
    connected["pages"][0]["connections"] = [{
        "id": "wire-1",
        "from": {"symbolId": "motor-a", "pinIndex": 0},
        "to": {"symbolId": "motor-b", "pinIndex": 1},
        "waypoints": [{"xMm": 25.0, "yMm": 20.0}],
        "confidence": 0.98,
        "verified": True,
    }]
    jsonschema.validate(connected, schema)


def test_source_manifest_rejects_case_insensitive_duplicates_and_windows_ads(tmp_path, monkeypatch):
    import json
    from fastapi.testclient import TestClient
    from app import main as api

    cfg = tmp_path / "api_config.json"
    cfg.write_text(json.dumps({"api_token":"Q"*64,"bridge_config_path":str(tmp_path/"bridge.json"),"workspace_root":str(tmp_path/"ws")}), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", cfg)
    client = TestClient(api.app)
    headers = {"Authorization": "Bearer " + "Q"*64}
    for names in (["Diagram.png", "diagram.PNG"], ["drawing.png:stream"]):
        response = client.post("/v1/jobs/from-model", headers=headers, json={"model":base_model(), "sourceManifest":names})
        assert response.status_code == 422


def test_health_endpoint_identifies_the_actual_package_root():
    from fastapi.testclient import TestClient
    from app import main as api

    response = TestClient(api.app).get("/health")
    assert response.status_code == 200
    assert Path(response.json()["packageRoot"]).resolve() == api.PACKAGE_DIR.resolve()



def test_safe_project_name_collision_can_retry_same_reference_job_without_reupload(tmp_path, monkeypatch):
    import json
    import uuid
    from fastapi.testclient import TestClient
    from app import main as api

    workspace = tmp_path / "workspace"
    config_path = tmp_path / "api_config.json"
    template = tmp_path / "GB_tpl001.ept"
    template.write_bytes(b"test template")
    config_path.write_text(json.dumps({
        "api_token": "C" * 64,
        "bridge_config_path": str(tmp_path / "bridge.config.json"),
        "workspace_root": str(workspace),
    }), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)

    job_id = str(uuid.uuid4())
    job_folder = workspace / "jobs" / job_id
    source_folder = job_folder / "source"
    source_folder.mkdir(parents=True)
    (job_folder / "attempts").mkdir()
    (source_folder / "page_001.jpg").write_bytes(b"source-image")
    meta = {
        "jobId": job_id, "projectName": "project123", "status": "build_failed",
        "createdAt": "2026-12-05T00:00:00+00:00", "updatedAt": "2026-12-05T00:00:00+00:00",
        "imageCount": 1, "totalBytes": 12, "modelReady": True, "validated": True,
        "buildStarted": True,
        "images": [
            {"index": 1, "originalName": "photo_1.jpg", "storedName": "page_001.jpg",
             "inferredPageNumber": 1, "width": 1280, "height": 960},
        ],
        "archives": [],
    }
    (job_folder / "job.json").write_text(json.dumps(meta), encoding="utf-8")
    failed_result = {
        "ok": False,
        "stage": "build_result_verification_failed",
        "error": "System.IO.IOException: The target EPLAN project already exists. Choose a different project.name; existing data will not be overwritten.",
        "detail": "System.IO.IOException: The target EPLAN project already exists.",
        "partialProjectMayExist": False,
        "pagesCreatedBeforeFailure": 0,
        "sourcePageImagesCreatedBeforeFailure": 0,
        "nativeSymbolsCreatedBeforeFailure": 0,
        "textObjectsCreatedBeforeFailure": 0,
        "graphicalLineSegmentsCreatedBeforeFailure": 0,
        "electricalConnectionsCreatedBeforeFailure": 0,
        "instruction": "No output project was created.",
    }
    (job_folder / "result.json").write_text(json.dumps(failed_result), encoding="utf-8")

    def fake_bridge_request(method, path, payload=None, timeout=30):
        if method == "GET" and path == "/image-project/capabilities":
            return {"ok": True, "templates": [{"name": "GB_tpl001", "path": str(template)}]}
        raise AssertionError("Unexpected Bridge call: " + method + " " + path)
    monkeypatch.setattr(api, "bridge_request", fake_bridge_request)

    client = TestClient(api.app)
    headers = {"Authorization": "Bearer " + "C" * 64}

    latest = client.get("/v1/latest-job", headers=headers)
    assert latest.status_code == 200
    assert latest.json()["jobId"] == job_id
    assert latest.json()["retryableBuildFailure"] is True

    prepared = client.post(
        f"/v1/jobs/{job_id}/reference-model",
        headers=headers,
        json={"project_name": "project123_images_ref_20261205_1125", "templatePath": str(template)},
    )
    assert prepared.status_code == 200, prepared.text
    assert prepared.json()["retriedAfterSafeNameCollision"] is True

    updated_meta = client.get(f"/v1/jobs/{job_id}", headers=headers).json()
    assert updated_meta["buildStarted"] is False
    assert updated_meta["projectName"] == "project123_images_ref_20261205_1125"
    assert (job_folder / "result.json").exists() is False
    archived_failures = list((job_folder / "attempts").glob("build_failure_*.json"))
    assert len(archived_failures) == 1
    assert json.loads(archived_failures[0].read_text(encoding="utf-8"))["partialProjectMayExist"] is False

    model = client.get(f"/v1/jobs/{job_id}/model", headers=headers).json()
    assert model["project"]["name"] == "project123_images_ref_20261205_1125"
    latest_after_retry = client.get("/v1/latest-job", headers=headers).json()
    assert latest_after_retry["jobId"] == job_id
    assert latest_after_retry.get("retryableBuildFailure") is None


def test_partial_eplan_build_failure_is_never_reopened_for_automatic_retry(tmp_path, monkeypatch):
    import json
    import uuid
    from fastapi.testclient import TestClient
    from fastapi import HTTPException
    from app import main as api

    workspace = tmp_path / "workspace"
    config_path = tmp_path / "api_config.json"
    template = tmp_path / "GB_tpl001.ept"
    template.write_bytes(b"test template")
    config_path.write_text(json.dumps({
        "api_token": "P" * 64,
        "bridge_config_path": str(tmp_path / "bridge.config.json"),
        "workspace_root": str(workspace),
    }), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)

    job_id = str(uuid.uuid4())
    job_folder = workspace / "jobs" / job_id
    source_folder = job_folder / "source"
    source_folder.mkdir(parents=True)
    (source_folder / "page_001.jpg").write_bytes(b"source-image")
    (job_folder / "job.json").write_text(json.dumps({
        "jobId": job_id, "projectName": "project123", "status": "build_failed",
        "imageCount": 1, "buildStarted": True,
        "images": [{"storedName": "page_001.jpg", "originalName": "photo_1.jpg", "width": 1280, "height": 960}],
    }), encoding="utf-8")
    (job_folder / "result.json").write_text(json.dumps({
        "ok": False, "stage": "build_result_verification_failed",
        "error": "The target EPLAN project already exists.",
        "partialProjectMayExist": True,
        "pagesCreatedBeforeFailure": 1,
        "instruction": "Inspect the output before retrying.",
    }), encoding="utf-8")

    client = TestClient(api.app)
    headers = {"Authorization": "Bearer " + "P" * 64}
    latest = client.get("/v1/latest-job", headers=headers)
    assert latest.status_code == 200
    assert latest.json()["found"] is False

    response = client.post(
        f"/v1/jobs/{job_id}/reference-model",
        headers=headers,
        json={"project_name": "project123_retry", "templatePath": str(template)},
    )
    assert response.status_code == 409


def native_connection_model():
    model = base_model()
    page = model["pages"][0]
    page["symbols"][0]["id"] = "motor-a"
    second = dict(page["symbols"][0])
    second.update({"id": "terminal-b", "deviceTag": "-X1", "xMm": 50.0})
    page["symbols"].append(second)
    page["connections"] = [{
        "id": "wire-a-b",
        "from": {"symbolId": "motor-a", "pinIndex": 0},
        "to": {"symbolId": "terminal-b", "pinIndex": 2},
        "waypoints": [{"xMm": 30.0, "yMm": 20.0}],
        "confidence": 0.97,
        "verified": True,
    }]
    return model


def test_verified_native_pin_to_pin_connection_passes_local_validation():
    assert validate_model_local(native_connection_model(), {"page_001.png"}) == []


def test_native_connection_rejects_missing_or_foreign_symbol_id():
    model = native_connection_model()
    model["pages"][0]["connections"][0]["to"]["symbolId"] = "not-on-this-page"
    errors = validate_model_local(model, {"page_001.png"})
    assert any("to symbolId must reference a symbol on this page" in error for error in errors)


def test_native_connection_rejects_boolean_and_negative_pin_indices():
    for value in (True, -1):
        model = native_connection_model()
        model["pages"][0]["connections"][0]["from"]["pinIndex"] = value
        errors = validate_model_local(model, {"page_001.png"})
        assert any("from pinIndex must be a zero-based logical Function.Pins index" in error for error in errors)


def test_native_connection_rejects_self_connection_and_unverified_topology():
    model = native_connection_model()
    connection = model["pages"][0]["connections"][0]
    connection["to"] = dict(connection["from"])
    errors = validate_model_local(model, {"page_001.png"})
    assert any("cannot connect a pin to itself" in error for error in errors)

    model = native_connection_model()
    model["pages"][0]["connections"][0]["verified"] = False
    errors = validate_model_local(model, {"page_001.png"})
    assert any("is not marked verified" in error for error in errors)


def test_native_connection_rejects_duplicate_symbol_ids_and_duplicate_waypoints():
    model = native_connection_model()
    model["pages"][0]["symbols"][1]["id"] = model["pages"][0]["symbols"][0]["id"]
    errors = validate_model_local(model, {"page_001.png"})
    assert any("duplicate symbol id" in error for error in errors)

    model = native_connection_model()
    model["pages"][0]["connections"][0]["waypoints"] = [
        {"xMm": 25.0, "yMm": 20.0}, {"xMm": 25.0, "yMm": 20.0}
    ]
    errors = validate_model_local(model, {"page_001.png"})
    assert any("consecutive duplicate waypoints" in error for error in errors)

    model = native_connection_model()
    model["pages"][0]["connections"].append(dict(model["pages"][0]["connections"][0]))
    errors = validate_model_local(model, {"page_001.png"})
    assert any("duplicate connection id" in error for error in errors)

    model = native_connection_model()
    del model["pages"][0]["connections"][0]["id"]
    errors = validate_model_local(model, {"page_001.png"})
    assert any("id must be a safe identifier" in error for error in errors)


def test_source_image_reference_page_rejects_native_vector_connections():
    model = native_connection_model()
    page = model["pages"][0]
    page["sourceImageOnly"] = True
    page["sourceWidthPx"] = 1280
    page["sourceHeightPx"] = 960
    errors = validate_model_local(model, {"page_001.png"})
    assert any("sourceImageOnly pages cannot contain vector objects or electrical connections" in error for error in errors)


def test_symbol_rotation_is_limited_to_quarter_turns():
    for value in (45, -90, 360, True):
        model = base_model()
        model["pages"][0]["symbols"][0]["rotationDeg"] = value
        errors = validate_model_local(model, {"page_001.png"})
        assert any("rotationDeg must be 0, 90, 180 or 270" in error for error in errors)


def test_eplan_symbol_pin_catalog_route_is_read_only_and_authenticated(tmp_path, monkeypatch):
    import json
    from fastapi.testclient import TestClient
    from app import main as api

    cfg = tmp_path / "api_config.json"
    cfg.write_text(json.dumps({
        "api_token": "K" * 64,
        "bridge_config_path": str(tmp_path / "bridge.json"),
        "workspace_root": str(tmp_path / "workspace"),
    }), encoding="utf-8")
    (tmp_path / "bridge.json").write_text(json.dumps({"token": "B" * 64}), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", cfg)
    calls = []

    catalog = {
        "ok": True, "stage": "read_only_symbol_pin_catalog", "readOnly": True,
        "functionPinCount": 4, "mappedFunctionPinCount": 4,
        "functionPins": [{"index": 0, "name": "U", "mappedToSymbolConnPoint": True}],
        "graphicalConnectionPointCount": 4,
    }

    def fake_bridge_request(method, path, payload=None, timeout=30):
        calls.append((method, path, payload, timeout))
        return {
            "ok": True,
            "bridgeAction": "EplanImageProjectCapabilities",
            "symbolPinCatalog": catalog,
        }

    monkeypatch.setattr(api, "bridge_request", fake_bridge_request)
    client = TestClient(api.app)
    response = client.get("/v1/eplan/symbol-pins", headers={"Authorization": "Bearer " + "K" * 64})
    assert response.status_code == 200
    assert response.json()["readOnly"] is True
    assert response.json()["stage"] == "read_only_symbol_pin_catalog"
    assert response.json()["catalogTransport"] == "embedded-in-capabilities"
    assert response.json()["bridgeAction"] == "EplanImageProjectCapabilities"
    assert calls == [("GET", "/image-project/symbol-pins", None, 60)]


def test_addin_native_writer_uses_real_eplan_connection_objects_and_exact_pin_verification():
    source = (ROOT / "AddIn" / "src" / "EplanImageProjectAddin.cs").read_text(encoding="utf-8")
    assert "using Eplan.EplApi.HEServices;" in source
    assert "new DynamicConnectionLine()" in source
    assert "connectionLine.Create(page);" in source
    assert "connectionLine.SetGraphics(route[i], route[i + 1]);" in source
    assert "new Generate().Connections(createdProject);" in source
    assert "HasNativeConnection(fromFunction, fromPinIndex, toFunction, toPinIndex)" in source
    assert "startPin.Index == sourcePinIndex" in source
    assert "endPin.Index == targetPinIndex" in source
    assert "GetInstalledFunctionPinCatalog(currentProject, symbolSpec)" in source


def test_addin_resolves_symbol_libraries_from_project_or_system_masterdata():
    source = (ROOT / "AddIn" / "src" / "EplanImageProjectAddin.cs").read_text(encoding="utf-8")
    helper_start = source.index("private static SymbolLibraryLease OpenSymbolLibrary")
    helper_end = source.index("private static List<Dictionary<string, object>> GetInstalledFunctionPinCatalog", helper_start)
    helper = source[helper_start:helper_end]
    assert "new SymbolLibrary(project, libraryName)" in helper
    assert "new SymbolLibrary()" in helper
    assert "systemLibrary.Initialize(libraryName)" in helper
    assert "systemLibrary.Close" not in helper
    assert "could not be opened from either the target project or EPLAN's system master-data pool" in helper
    build_start = source.index("public static bool BuildCurrentJob()")
    build_end = source.index("private static SymbolLibraryLease OpenSymbolLibrary", build_start)
    build = source[build_start:build_end]
    assert "OpenProjectSymbolLibraryForBuild(createdProject, libraryName)" in build
    assert "symbolLibraryCache" in build
    assert "openedSymbolLibraries[i].Dispose()" in build
    assert "finally" in build



def test_addin_copies_system_symbol_library_into_output_project_before_function_creation():
    source = (ROOT / "AddIn" / "src" / "EplanImageProjectAddin.cs").read_text(encoding="utf-8")
    assert "using System.Collections.Specialized;" in source
    build_start = source.index("public static bool BuildCurrentJob()")
    build_end = source.index("private static SymbolLibraryLease OpenSymbolLibrary", build_start)
    build = source[build_start:build_end]
    assert "OpenProjectSymbolLibraryForBuild(createdProject, libraryName)" in build
    assert build.index("OpenProjectSymbolLibraryForBuild(createdProject, libraryName)") < build.index("function.Create(createdProject, variant);")

    helper_start = source.index("private static SymbolLibraryLease OpenProjectSymbolLibraryForBuild")
    helper_end = source.index("private static List<Dictionary<string, object>> GetInstalledFunctionPinCatalog", helper_start)
    helper = source[helper_start:helper_end]
    assert "masterData.SystemEntries" in helper
    assert 'String.Equals(Path.GetExtension(fileName), ".slk"' in helper
    assert "masterData.AddToProjectEx(project, requestedFiles)" in helper
    assert "new SymbolLibrary(project, libraryName)" in helper
    assert "Symbol library '" in helper
    assert "could not add symbol library" in helper



def test_addin_completes_output_masterdata_and_preflights_function_definition():
    source = (ROOT / "AddIn" / "src" / "EplanImageProjectAddin.cs").read_text(encoding="utf-8")
    build_start = source.index("public static bool BuildCurrentJob()")
    build_end = source.index("private static SymbolLibraryLease OpenSymbolLibrary", build_start)
    build = source[build_start:build_end]
    assert "projectMasterdata.CompleteProject(createdProject);" in build
    assert build.index("projectMasterdata.CompleteProject(createdProject);") < build.index("page.Create(createdProject")
    assert "transientCheck.CreateTransient(createdProject, variant);" in build
    assert "FunctionDefinition definition = transientCheck.FunctionDefinition;" in build
    assert "definition == null || !definition.IsValid" in build
    assert build.index("transientCheck.CreateTransient(createdProject, variant);") < build.index("function.Create(createdProject, variant);")
    assert build.index("function.Create(createdProject, variant);") < build.index("function.Page = page;")
    assert "function.Create(page, variant);" not in build
    assert "successful transient FunctionDefinition preflight" in build
    assert "projectMasterdata.Dispose()" in build
    assert "transientCheck.Dispose()" in build


def test_addin_embeds_read_only_symbol_pin_catalog_in_capabilities_action():
    source = (ROOT / "AddIn" / "src" / "EplanImageProjectAddin.cs").read_text(encoding="utf-8")
    assert 'Name = "EplanImageProjectCapabilities"' in source
    assert "result[\"symbolPinCatalog\"] = ReadSymbolPinCatalog();" in source
    assert "symbolPinCatalogMode" in source
    assert "private static Dictionary<string, object> ReadSymbolPinCatalog()" in source
    assert "variant.ConnectionPoints" in source
    assert "transientFunction.CreateTransient(project, variant)" in source
    assert "Pin[] logicalPins = transientFunction.Pins" in source
    assert "pin.SymbolConnPoint" in source
    assert '"functionPinCount"' in source
    assert '"graphicalConnectionPointCount"' in source
    assert '"pinIndexContract"' in source
    assert '"readOnly", true' in source
    catalog_start = source.index("private static Dictionary<string, object> ReadSymbolPinCatalog()")
    catalog_end = source.index("private static object ReadPublicProperty", catalog_start)
    catalog = source[catalog_start:catalog_end]
    assert "CreateProject" not in catalog
    assert "CreateTransient" in catalog
    assert "transientFunction.Dispose()" in catalog
    assert "EplanImageProjectSymbolPins" not in source


def test_bridge_routes_symbol_pin_diagnostic_through_known_capabilities_action():
    source = (ROOT / "Bridge" / "src" / "Program.cs").read_text(encoding="utf-8")
    route = source[source.index('req.Path == "/image-project/symbol-pins"'):]
    assert 'RunImageProjectAction("", "EplanImageProjectCapabilities", "capabilities.json", false, 45)' in route


def test_addin_native_connection_verification_checks_logical_pin_and_graphical_mapping():
    source = (ROOT / "AddIn" / "src" / "EplanImageProjectAddin.cs").read_text(encoding="utf-8")
    assert "Pin[] pins = function.Pins" in source
    assert "pin.SymbolConnPoint == null" in source
    assert "startPin.Index == sourcePinIndex" in source
    assert "endPin.Index == targetPinIndex" in source
    assert "startPoint.Equals(expectedSourcePin.SymbolConnPoint)" in source
    assert "endPoint.Equals(expectedTargetPin.SymbolConnPoint)" in source


def pin_designation_model():
    model = base_model()
    model["pages"][0]["symbols"][0]["pinDesignations"] = [{
        "pinIndex": 0,
        "designation": "U",
        "confidence": 0.98,
        "verified": True,
    }]
    return model


def test_verified_native_function_pin_designation_passes_local_validation():
    assert validate_model_local(pin_designation_model(), {"page_001.png"}) == []


def test_native_function_pin_designation_rejects_bad_index_duplicate_and_boolean():
    for value in (True, -1, 1025):
        model = pin_designation_model()
        model["pages"][0]["symbols"][0]["pinDesignations"][0]["pinIndex"] = value
        errors = validate_model_local(model, {"page_001.png"})
        assert any("pinIndex must be a zero-based Function.Pins index" in error for error in errors)

    model = pin_designation_model()
    model["pages"][0]["symbols"][0]["pinDesignations"].append({
        "pinIndex": 0, "designation": "V", "confidence": 0.98, "verified": True
    })
    errors = validate_model_local(model, {"page_001.png"})
    assert any("duplicate pin designation index" in error for error in errors)


def test_native_function_pin_designation_requires_review_and_confidence():
    model = pin_designation_model()
    model["pages"][0]["symbols"][0]["pinDesignations"][0]["verified"] = False
    errors = validate_model_local(model, {"page_001.png"})
    assert any("pin designation 1 is not verified" in error for error in errors)

    model = pin_designation_model()
    model["pages"][0]["symbols"][0]["pinDesignations"][0]["confidence"] = 0.89
    errors = validate_model_local(model, {"page_001.png"})
    assert any("pin designation 1 confidence must be a number from 0.90 to 1.00" in error for error in errors)


def test_model_schema_accepts_verified_function_pin_designations():
    import json
    import jsonschema

    from app.main import PACKAGE_DIR
    schema = json.loads((PACKAGE_DIR / "api" / "samples" / "model.schema.json").read_text(encoding="utf-8"))
    model = pin_designation_model()
    jsonschema.Draft202012Validator.check_schema(schema)
    jsonschema.validate(model, schema)


def test_addin_writes_native_pin_designations_to_eplan_function_property():
    source = (ROOT / "AddIn" / "src" / "EplanImageProjectAddin.cs").read_text(encoding="utf-8")
    assert "function.Properties.FUNC_CONNECTIONDESIGNATION[logicalPinIndex + 1] = designation;" in source
    assert "GetFunctionPin(function, logicalPinIndex" in source
    assert "GetInstalledFunctionPinCatalog(currentProject, symbolSpec)" in source
    assert "Pin designation index " in source


def test_symbol_pin_api_reports_missing_embedded_catalog_as_clear_error(tmp_path, monkeypatch):
    import json
    from fastapi.testclient import TestClient
    from app import main as api

    cfg = tmp_path / "api_config.json"
    cfg.write_text(json.dumps({
        "api_token": "M" * 64,
        "bridge_config_path": str(tmp_path / "bridge.json"),
        "workspace_root": str(tmp_path / "workspace"),
    }), encoding="utf-8")
    (tmp_path / "bridge.json").write_text(json.dumps({"token": "B" * 64}), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", cfg)

    monkeypatch.setattr(api, "bridge_request", lambda *args, **kwargs: {
        "ok": True, "bridgeAction": "EplanImageProjectCapabilities",
        "supportedNativeObjects": ["SymbolReference/Function"],
    })
    client = TestClient(api.app)
    response = client.get("/v1/eplan/symbol-pins", headers={"Authorization": "Bearer " + "M" * 64})
    assert response.status_code == 502
    detail = response.json()["detail"]
    assert detail["stage"] == "read_only_symbol_pin_catalog"
    assert "did not include the embedded symbolPinCatalog" in detail["error"]


def test_startup_requires_embedded_pin_catalog_without_second_eplan_action():
    source = (ROOT / "Run-All.ps1").read_text(encoding="utf-8")
    assert "$pinCatalogMode = [string]$caps.symbolPinCatalogMode" in source
    assert "embedded symbol-pin diagnostics are not advertised" in source
    assert "no second EPLAN action registration is required" in source



def test_symbol_pin_ui_accepts_embedded_catalog_and_shows_raw_diagnostics():
    source = (ROOT / "web" / "index.html").read_text(encoding="utf-8")
    assert "const responseData = await api('/v1/eplan/symbol-pins');" in source
    assert "responseData.symbolPinCatalog" in source
    assert "const result = nestedCatalog || responseData;" in source
    assert "responseKeys:" in source
    assert "received: responseData" in source
    assert "usedEmbeddedCatalog: !!nestedCatalog" in source



def test_local_vision_panel_calls_job_analysis_and_renders_authenticated_previews():
    from app.main import WEB_UI_PATH

    html = WEB_UI_PATH.read_text(encoding="utf-8")
    assert 'id="runLocalAnalysis"' in html
    assert 'id="analysisPages"' in html
    assert 'id="runOcr"' in html
    assert 'id="orientationOverrides"' in html
    assert "orientationOverrides[String(pageNumber)] = rotation" in html
    assert "orientationCorrectionsApplied" in html
    assert "async function runLocalAnalysis()" in html
    assert "'/v1/jobs/' + encodeURIComponent(activeJob.jobId) + '/analyze'" in html
    assert "'/v1/jobs/' + encodeURIComponent(activeJob.jobId) + '/analysis'" in html
    assert "analysis/previews/" in html
    assert "summary.circularShapeCandidates" in html
    assert "URL.createObjectURL(blob)" in html
    assert "No symbol or electrical connection" not in html



def test_addin_uses_non_deprecated_project_function_creation_overload():
    source = (ROOT / "AddIn" / "src" / "EplanImageProjectAddin.cs").read_text(encoding="utf-8")
    build_start = source.index("public static bool BuildCurrentJob()")
    build_end = source.index("private static SymbolLibraryLease OpenSymbolLibrary", build_start)
    build = source[build_start:build_end]
    assert "function.Create(createdProject, variant);" in build
    assert "function.Page = page;" in build
    assert "function.Location = new PointD(GetDouble(Get(symbolSpec, \"xMm\")), GetDouble(Get(symbolSpec, \"yMm\")));" in build
    assert "function.Create(page, variant);" not in build
    assert build.index("function.Create(createdProject, variant);") < build.index("function.Page = page;")
    assert build.index("function.Page = page;") < build.index("function.Location = new PointD(GetDouble(Get(symbolSpec, \"xMm\")), GetDouble(Get(symbolSpec, \"yMm\")));")


def test_addin_build_result_exposes_masterdata_and_function_definition_preflight():
    source = (ROOT / "AddIn" / "src" / "EplanImageProjectAddin.cs").read_text(encoding="utf-8")
    build_start = source.index("public static bool BuildCurrentJob()")
    build_end = source.index("private static SymbolLibraryLease OpenSymbolLibrary", build_start)
    build = source[build_start:build_end]
    assert 'success["projectMasterdataCompleted"]' not in build
    assert '"projectMasterdataCompleted"' in build
    assert '"functionDefinitionPreflightCount"' in build
    assert 'fail["functionDefinitionPreflightCount"]' in build
    assert "functionDefinitionPreflightCount++;" in build



def test_restore_overlays_preserve_local_image_pipeline_and_eplan_writer():
    pairs = [
        ("AddIn/src/EplanImageProjectAddin.cs", "bootstrap-overrides/AddIn/src/EplanImageProjectAddin.cs"),
        ("api/app/main.py", "bootstrap-overrides/api/app/main.py"),
        ("api/app/local_vision.py", "bootstrap-overrides/api/app/local_vision.py"),
        ("api/requirements.txt", "bootstrap-overrides/api/requirements.txt"),
        ("web/index.html", "bootstrap-overrides/web/index.html"),
        ("tests/test_model_validation.py", "bootstrap-overrides/tests/test_model_validation.py.overlay"),
        ("RESTORE_SOURCE.bat", "bootstrap-overrides/RESTORE_SOURCE.bat"),
        ("docs/LOCAL_IMAGE_ANALYSIS_FA.md", "bootstrap-overrides/docs/LOCAL_IMAGE_ANALYSIS_FA.md"),
        ("docs/EPLAN_API_NOTES.md", "bootstrap-overrides/docs/EPLAN_API_NOTES.md"),
    ]
    for source_name, overlay_name in pairs:
        source = (ROOT / source_name).read_bytes()
        overlay = (ROOT / "bootstrap-overrides" / Path(overlay_name).relative_to("bootstrap-overrides")).read_bytes()
        assert source == overlay, f"Restore overlay is stale: {overlay_name}"

    restore_script = (ROOT / "RESTORE_SOURCE.bat").read_text(encoding="utf-8")
    assert "api\\app\\local_vision.py" in restore_script
    assert "api\\requirements.txt" in restore_script
    assert "docs\\LOCAL_IMAGE_ANALYSIS_FA.md" in restore_script
    assert "$req=Join-Path $root 'api\\requirements-dev.txt';" in restore_script
    assert "api\\requirements.txt','api\\requirements.txt" not in restore_script


def _synthetic_electrical_image_bytes():
    import io
    from PIL import Image, ImageDraw

    image = Image.new("RGB", (1280, 960), "white")
    draw = ImageDraw.Draw(image)
    draw.line((100, 450, 1180, 450), fill="black", width=5)
    draw.line((640, 140, 640, 820), fill="black", width=5)
    draw.rectangle((300, 240, 460, 640), outline="black", width=5)
    draw.ellipse((775, 375, 825, 425), outline="black", width=5)
    draw.text((70, 55), "2M3 U V W PE", fill="black")
    buffer = io.BytesIO()
    image.save(buffer, format="PNG")
    return buffer.getvalue()




def _synthetic_title_block_image():
    from PIL import Image, ImageDraw

    image = Image.new("L", (1200, 900), 255)
    draw = ImageDraw.Draw(image)
    draw.rectangle((50, 680, 1150, 860), outline=0, width=5)
    for y in (710, 750, 800):
        draw.line((50, y, 1150, y), fill=0, width=4)
    for x in (220, 500, 700, 930):
        draw.line((x, 680, x, 860), fill=0, width=4)
    # A few central drawing features provide geometry outside the title-block band.
    draw.line((120, 450, 1080, 450), fill=0, width=4)
    draw.line((600, 300, 600, 620), fill=0, width=4)
    draw.ellipse((760, 420, 820, 480), outline=0, width=4)
    return image


def test_local_orientation_detector_handles_all_four_right_angle_corrections():
    import numpy as np
    from app.local_vision import _detect_page_orientation

    upright = _synthetic_title_block_image()
    cases = (
        (upright, 0),
        (upright.rotate(180, expand=True), 180),
        (upright.rotate(-90, expand=True), 90),
        (upright.rotate(90, expand=True), -90),
    )
    for image, expected_rotation in cases:
        result = _detect_page_orientation(np.asarray(image, dtype=np.uint8))
        assert result["status"] == "confident"
        assert result["recommendedRotationDeg"] == expected_rotation
        assert result["bestScore"] >= 0.08
        assert result["dominanceRatio"] >= 1.25


def test_local_orientation_detector_leaves_dense_ambiguous_table_unrotated():
    import numpy as np
    from PIL import Image, ImageDraw
    from app.local_vision import _detect_page_orientation

    image = Image.new("L", (1200, 900), 255)
    draw = ImageDraw.Draw(image)
    for x in range(40, 1161, 80):
        draw.line((x, 30, x, 870), fill=0, width=3)
    for y in range(30, 871, 65):
        draw.line((40, y, 1160, y), fill=0, width=3)

    result = _detect_page_orientation(np.asarray(image, dtype=np.uint8))
    assert result["status"] == "uncertain"
    assert result["recommendedRotationDeg"] == 0


def test_orientation_coordinate_mapping_round_trips_source_points_and_boxes():
    from app.local_vision import _map_point_to_source, _map_box_to_source

    source_width, source_height = 100, 60
    source_point = (10.0, 20.0)
    oriented_points = {
        0: (10.0, 20.0),
        180: (89.0, 39.0),
        90: (20.0, 89.0),
        -90: (39.0, 10.0),
    }
    for rotation, oriented_point in oriented_points.items():
        mapped = _map_point_to_source(
            oriented_point[0], oriented_point[1],
            rotation, source_width, source_height, 1.0,
        )
        assert mapped == source_point

    # A 10x8 source box at x=10,y=20 transforms into the correct swapped
    # rectangle for quarter turns and returns to the same source bounding box.
    for rotation, box in {
        0: (10.0, 20.0, 10.0, 8.0),
        180: (79.0, 31.0, 10.0, 8.0),
        90: (20.0, 79.0, 8.0, 10.0),
        -90: (31.0, 10.0, 8.0, 10.0),
    }.items():
        mapped_box = _map_box_to_source(
            *box, rotation, source_width, source_height, 1.0,
        )
        assert mapped_box == (10.0, 20.0, 10.0, 8.0)



def test_analysis_auto_corrects_inverted_page_on_copy_and_maps_geometry_to_source(tmp_path):
    import hashlib
    from app.local_vision import analyze_image_file

    source_image = _synthetic_title_block_image().rotate(180, expand=True).convert("RGB")
    source_path = tmp_path / "inverted_page.png"
    source_image.save(source_path)
    source_hash = hashlib.sha256(source_path.read_bytes()).hexdigest()

    result = analyze_image_file(
        source_path,
        page_number=17,
        preview_directory=tmp_path / "auto_previews",
        max_dimension=1200,
        run_ocr=False,
    )

    orientation = result["preprocessing"]["orientationDetection"]
    assert orientation["status"] == "confident"
    assert orientation["recommendedRotationDeg"] == 180
    assert orientation["appliedRotationDeg"] == 180
    assert orientation["appliedToAnalysis"] is True
    assert orientation["sourceImageChanged"] is False
    assert result["image"]["analysisRotationDeg"] == 180
    assert result["lineSegments"]
    assert all(item["coordinateFrame"] == "original-image-pixels" for item in result["lineSegments"])
    assert hashlib.sha256(source_path.read_bytes()).hexdigest() == source_hash
    assert (tmp_path / "auto_previews" / "page_017_overlay.png").is_file()


def test_analysis_manual_rotation_changes_only_analysis_copy_and_maps_candidates_back(tmp_path):
    import hashlib
    import numpy as np
    from app.local_vision import analyze_image_file

    source_image = _synthetic_title_block_image().convert("RGB")
    buffer = tmp_path / "source_page.png"
    source_image.save(buffer)
    source_hash = hashlib.sha256(buffer.read_bytes()).hexdigest()

    result = analyze_image_file(
        buffer,
        page_number=17,
        preview_directory=tmp_path / "previews",
        max_dimension=1200,
        run_ocr=False,
        orientation_override_deg=180,
    )

    orientation = result["preprocessing"]["orientationDetection"]
    assert orientation["status"] == "manual_override"
    assert orientation["appliedRotationDeg"] == 180
    assert orientation["appliedToAnalysis"] is True
    assert orientation["sourceImageChanged"] is False
    assert result["image"]["analysisRotationDeg"] == 180
    assert result["lineSegments"]
    assert all(item["coordinateFrame"] == "original-image-pixels" for item in result["lineSegments"])
    assert hashlib.sha256(buffer.read_bytes()).hexdigest() == source_hash


def test_local_vision_extracts_geometric_candidates_without_claiming_symbols_or_connections(tmp_path):
    from PIL import Image
    from app.local_vision import analyze_image_file

    source = tmp_path / "page_017.png"
    source.write_bytes(_synthetic_electrical_image_bytes())
    result = analyze_image_file(
        source,
        page_number=17,
        preview_directory=tmp_path / "previews",
        max_dimension=1200,
        run_ocr=False,
    )

    assert result["pageNumber"] == 17
    assert result["image"]["widthPx"] == 1280
    assert result["image"]["heightPx"] == 960
    assert result["preprocessing"]["adaptiveThreshold"] is True
    assert result["preprocessing"]["deskew"]["applied"] is False
    assert result["preprocessing"]["orientationDetection"]["status"] == "uncertain"
    assert result["preprocessing"]["orientationDetection"]["appliedToAnalysis"] is False
    assert result["preprocessing"]["orientationDetection"]["sourceImageChanged"] is False
    assert result["image"]["analysisRotationDeg"] == 0
    geometry_roi = result["preprocessing"]["geometryAnalysisRegionPx"]
    assert geometry_roi["coordinateFrame"] == "original-image-pixels"
    assert 0 < geometry_roi["left"] < geometry_roi["right"] < result["image"]["widthPx"]
    assert 0 < geometry_roi["top"] < geometry_roi["bottom"] < result["image"]["heightPx"]
    assert result["lineSegments"]
    assert all(item["verified"] is False for item in result["lineSegments"])
    assert result["shapeAnalysis"]["status"] == "geometric_candidates"
    assert result["shapeAnalysis"]["circleCandidateCount"] >= 1
    assert all(item["verified"] is False for item in result["shapeAnalysis"]["circleCandidates"])
    assert result["symbolAnalysis"]["status"] == "not_configured"
    assert result["symbolAnalysis"]["candidates"] == []
    assert result["electricalConnections"] == []
    assert result["review"]["verifiedObjectsCreated"] == 0
    assert result["textAnalysis"]["status"] == "disabled"
    assert (tmp_path / "previews" / "page_017_clean.png").is_file()
    assert (tmp_path / "previews" / "page_017_overlay.png").is_file()


def test_local_image_analysis_job_endpoint_saves_report_and_authenticated_previews(tmp_path, monkeypatch):
    import json
    from fastapi.testclient import TestClient
    from app import main as api

    workspace = tmp_path / "workspace"
    config_path = tmp_path / "api_config.json"
    config_path.write_text(json.dumps({
        "api_token": "V" * 64,
        "bridge_config_path": str(tmp_path / "bridge.config.json"),
        "workspace_root": str(workspace),
    }), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)
    monkeypatch.setattr(api, "bridge_request", lambda *args, **kwargs: (_ for _ in ()).throw(AssertionError("Local image analysis must not call EPLAN Bridge")))

    client = TestClient(api.app)
    headers = {"Authorization": "Bearer " + "V" * 64}
    created = client.post(
        "/v1/jobs",
        headers=headers,
        data={"project_name": "Local_Vision_Test"},
        files=[("files", ("page_001.png", _synthetic_electrical_image_bytes(), "image/png"))],
    )
    assert created.status_code == 200, created.text
    job_id = created.json()["jobId"]
    job_folder = workspace / "jobs" / job_id
    job_metadata_before = json.loads((job_folder / "job.json").read_text(encoding="utf-8"))
    source_file = job_folder / "source" / job_metadata_before["images"][0]["storedName"]
    import hashlib
    source_hash_before = hashlib.sha256(source_file.read_bytes()).hexdigest()

    analyzed = client.post(
        f"/v1/jobs/{job_id}/analyze",
        headers=headers,
        json={"pages": [1], "maxDimension": 1200, "runOcr": False, "orientationOverrides": {"1": 180}},
    )
    assert analyzed.status_code == 200, analyzed.text
    summary = analyzed.json()
    assert summary["ok"] is True
    assert summary["stage"] == "local_image_analysis_complete"
    assert summary["processing"] == "local-only"
    assert summary["remoteRequests"] == 0
    assert summary["modelJsonChanged"] is False
    assert summary["pagesAnalyzed"] == 1
    assert summary["orientationCorrectionsApplied"] == 1
    assert summary["orientationManualOverrides"] == 1
    assert summary["orientationUncertainPages"] == 0
    assert summary["verifiedSymbols"] == 0
    assert summary["verifiedElectricalConnections"] == 0

    report_response = client.get(f"/v1/jobs/{job_id}/analysis", headers=headers)
    assert report_response.status_code == 200
    report = report_response.json()
    assert report["engineeringSafety"]["modelJsonChanged"] is False
    assert report["pages"][0]["symbolAnalysis"]["status"] == "not_configured"
    assert report["pages"][0]["electricalConnections"] == []
    assert report["pages"][0]["preprocessing"]["orientationDetection"]["status"] == "manual_override"
    assert report["pages"][0]["preprocessing"]["orientationDetection"]["appliedRotationDeg"] == 180
    assert report["pages"][0]["image"]["analysisRotationDeg"] == 180
    assert hashlib.sha256(source_file.read_bytes()).hexdigest() == source_hash_before

    preview = client.get(
        f"/v1/jobs/{job_id}/analysis/previews/page_001_overlay.png",
        headers=headers,
    )
    assert preview.status_code == 200
    assert preview.headers["content-type"].startswith("image/png")
    assert preview.content.startswith(b"\x89PNG")

    unauthenticated = client.get(f"/v1/jobs/{job_id}/analysis")
    assert unauthenticated.status_code == 401
    invalid_preview_name = client.get(
        f"/v1/jobs/{job_id}/analysis/previews/../../job.json",
        headers=headers,
    )
    assert invalid_preview_name.status_code in (400, 404)

    metadata = client.get(f"/v1/jobs/{job_id}", headers=headers).json()
    job_folder = workspace / "jobs" / job_id
    assert metadata["localImageAnalysis"]["pagesAnalyzed"] == 1
    assert (job_folder / "analysis" / "analysis.json").is_file()
    assert not (job_folder / "model.json").exists()


def test_local_image_analysis_rejects_invalid_page_selection_without_changing_job(tmp_path, monkeypatch):
    import json
    from fastapi.testclient import TestClient
    from app import main as api

    workspace = tmp_path / "workspace"
    config_path = tmp_path / "api_config.json"
    config_path.write_text(json.dumps({
        "api_token": "W" * 64,
        "bridge_config_path": str(tmp_path / "bridge.config.json"),
        "workspace_root": str(workspace),
    }), encoding="utf-8")
    monkeypatch.setattr(api, "CONFIG_PATH", config_path)
    client = TestClient(api.app)
    headers = {"Authorization": "Bearer " + "W" * 64}
    created = client.post(
        "/v1/jobs",
        headers=headers,
        data={"project_name": "Local_Vision_Invalid_Page"},
        files=[("files", ("page_001.png", _synthetic_electrical_image_bytes(), "image/png"))],
    )
    job_id = created.json()["jobId"]

    response = client.post(
        f"/v1/jobs/{job_id}/analyze",
        headers=headers,
        json={"pages": [17], "runOcr": False},
    )
    assert response.status_code == 422

    invalid_rotation = client.post(
        f"/v1/jobs/{job_id}/analyze",
        headers=headers,
        json={"pages": [1], "runOcr": False, "orientationOverrides": {"1": 45}},
    )
    assert invalid_rotation.status_code == 422

    missing_override_page = client.post(
        f"/v1/jobs/{job_id}/analyze",
        headers=headers,
        json={"runOcr": False, "orientationOverrides": {"999": 180}},
    )
    assert missing_override_page.status_code == 422
    metadata = client.get(f"/v1/jobs/{job_id}", headers=headers).json()
    assert "localImageAnalysis" not in metadata
    assert not (workspace / "jobs" / job_id / "analysis").exists()
