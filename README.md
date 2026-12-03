# imageToEplan — EPLAN P8 2022

The repository includes a SHA-256-verified source bootstrap archive: imageToEplan_source_bundle.zip.

## First-time setup

1. Clone or update this repository in F:\imageToEplan.
2. Run RESTORE_SOURCE.bat. It verifies the archive SHA-256 and extracts the complete API, Bridge, Add-in, tests, and browser UI.
3. Run SEND_TO_GIT.bat once to publish the extracted source tree to main. Keep the tracked bootstrap ZIP unchanged.
4. Only after restoration, run RUN.bat to build/start the local services and EPLAN integration.

## Implemented foundation

- FastAPI image intake and local Jobs.
- Authenticated loopback Bridge with fixed allow-listed EPLAN routes.
- EPLAN 2022 Add-in writer for Circuit pages, symbol-backed functions, text and graphical line objects.
- Browser UI for camera, individual images, ZIP files, and Windows folder selection.
- Model validation, tests, one-click startup and guarded Git synchronization.

## Important engineering limitations

Automatic semantic conversion from image pixels into electrical symbols, device tags, pin numbers and circuit topology is not implemented. Native electrical Pin-to-Pin connection creation is also not implemented. Graphic lines are not electrical connections. Therefore, selecting an image folder alone does not yet produce a complete wired schematic. Models must be reviewed, and empty or unverified models are rejected.

The EPLAN Add-in must still be compiled and tested on the actual Windows installation with EPLAN Electric P8 2022 and its API DLLs. Python tests do not certify EPLAN runtime behavior.

## Local endpoints (after full source restoration)

- UI: http://127.0.0.1:8787/
- FastAPI Swagger: http://127.0.0.1:8787/docs
- Bridge: http://127.0.0.1:8765 (loopback only)

Keep all local API tokens, runtime configuration, drawings, and generated EPLAN projects out of Git.
