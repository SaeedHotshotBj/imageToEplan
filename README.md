# imageToEPLAN — EPLAN P8 2022

The complete source code is prepared as a checksum-verified Windows source bundle. This repository's bootstrap files let an existing clone restore the full application without overwriting the user's local Git metadata.

## First-time source restoration

Your local clone should be at `F:\imageToEplan`.

1. Run `GET_FROM_GIT.bat` to obtain the bootstrap scripts.
2. Download `imageToEplan_source_bundle.zip` from the ChatGPT conversation and copy it to the repository root (next to this README).
3. Run `RESTORE_SOURCE.bat`. It verifies SHA-256, extracts the source files, and removes the temporary ZIP.
4. Run `SEND_TO_GIT.bat` once and use commit message `Add complete imageToEplan application source`. This publishes all unpacked source files to this repository. Do not send images, project files or secrets.

After the first source commit, ordinary synchronization uses only `GET_FROM_GIT.bat` and `SEND_TO_GIT.bat`.

## Application purpose

A Windows-local application foundation for receiving electrical drawing photos (folder, camera, individual images or ZIP), maintaining image Jobs, validating a reviewed engineering JSON model and communicating with EPLAN Electric P8 2022 via FastAPI, a local authenticated Bridge and an EPLAN Add-in.

The full source bundle includes:

- `RUN.bat` and `Run-All.ps1` — build/start the local Bridge and Add-in, start the FastAPI service, and open the browser UI.
- `GET_FROM_GIT.bat` — safe fast-forward-only pull; refuses to overwrite a dirty working tree.
- `SEND_TO_GIT.bat` — commit and push; blocks local tokens, settings, images and EPLAN output files.
- `RESTORE_SOURCE.bat` — one-time checksum-verified bootstrap extraction.
- `api/` — FastAPI image intake, job/model validation and EPLAN orchestration.
- `Bridge/` and `AddIn/` — loopback-only Bridge and EPLAN 2022 API Add-in.
- `web/` — browser camera and Windows folder-selection UI.

## Critical engineering limitation

This release does **not** yet perform reliable automatic electrical-schematic interpretation from image pixels, and it does **not** create native electrical Pin-to-Pin connections. The current EPLAN writer creates Circuit pages, symbol-backed functions, texts and graphical line placements from a reviewed engineering model, then creates a new `.elk` project and `.edb` database from a real `.ept` template. A graphical line is not an electrical connection. Empty or unverified models are intentionally rejected. Therefore selecting a photo folder alone does not yet produce a complete wired schematic.

The EPLAN Add-in must be compiled and tested on the actual Windows installation with EPLAN P8 2022 and its API DLLs. A successful Python/JavaScript test run does not certify real EPLAN project creation.

## Local endpoints (after full source restoration)

- UI: `http://127.0.0.1:8787/`
- FastAPI Swagger: `http://127.0.0.1:8787/docs`
- Bridge: `http://127.0.0.1:8765` (loopback only; do not expose publicly)

Keep `API_ACCESS.txt`, `api/api-token.txt`, `api/api_config.json` and `Bridge/bin/bridge.config.json` private.
