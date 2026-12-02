# Image to EPLAN P8 2022

This repository currently contains the browser camera / image intake UI and its integration guide for the existing EPLAN Image-to-Project API package.

## Included

- `web/index.html`: capture pages from a webcam/mobile camera, select image files or ZIP archives, create an image Job, prepare a JSON model draft, upload a reviewed model, validate it, and request EPLAN project generation.
- `docs/INSTALL_FA.md`: exact steps to mount the UI into the local FastAPI package.

## Required backend

The HTML page is a front end; it does not create an ELK file by itself. It calls these authenticated local API endpoints:

- `GET /v1/eplan/capabilities`
- `POST /v1/jobs`
- `GET /v1/jobs/{jobId}`
- `PUT /v1/jobs/{jobId}/model`
- `POST /v1/jobs/{jobId}/validate`
- `POST /v1/jobs/{jobId}/build`
- `GET /v1/jobs/{jobId}/bundle`

It must be served from the same local FastAPI origin as the API. Follow [the Persian integration guide](docs/INSTALL_FA.md) to mount it into the existing `EPLAN_ImageToProject_API` package.

## EPLAN output and engineering limitation

The existing EPLAN 2022 writer creates a new project from an installed `.ept` template and saves the `.elk` project link with its `.edb` database. It creates Circuit pages, native symbol-backed Function/SymbolReference objects, text placements, and graphical line segments.

It does **not** yet infer a complete electrical schematic directly from pixels and does **not** create native pin-to-pin electrical connections. A reviewed engineering JSON model is required. Unverified objects are blocked, and non-empty `connections` arrays are rejected rather than guessed. A graphical line must not be treated as an electrical connection.

## Local security

Run the API on `127.0.0.1`. Do not expose the Bridge port to a LAN or the public internet. Keep `API_ACCESS.txt` and `bridge.config.json` private.
