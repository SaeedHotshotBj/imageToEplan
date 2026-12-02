# Image to EPLAN P8 2022

A local workflow for capturing electrical drawing pages from a webcam or uploading image files, preparing a reviewed engineering JSON model, validating it against EPLAN Electric P8 2022, and creating a native EPLAN project.

## What this repository is intended to do

- Capture pages from a webcam or mobile camera in a browser.
- Accept individual images or a ZIP archive (including numbered photo batches).
- Create an image job and a JSON engineering-model draft.
- Validate a reviewed model through the local API and the EPLAN add-in.
- Create a new EPLAN project from an installed `.ept` template, producing the `.elk` project link and its `.edb` database.

## Important engineering limitation

The current EPLAN writer creates Circuit pages, native symbol-backed Function/SymbolReference objects, text placements, and graphical line segments. It does **not** yet infer an electrical schematic directly from pixels, and it does **not** create native pin-to-pin electrical connections. A reviewed engineering JSON model is required; any unverified object is blocked, and non-empty `connections` arrays are rejected rather than guessed. A graphical line must not be treated as an electrical connection.

## Runtime

The Windows runtime requires EPLAN Electric P8 2022 with API/Remote Client available, Python 3.11+, and the existing local EPLAN Bridge configured at `Desktop\EPLAN_2022_Bridge`. Start EPLAN, then run `RUN.bat`. The control panel is served locally at:

- Camera / image intake UI: http://127.0.0.1:8787/
- API documentation: http://127.0.0.1:8787/docs

Keep the API and Bridge bound to loopback. Do not expose the Bridge port to a LAN or the public internet. Keep `API_ACCESS.txt` and `bridge.config.json` private.

See `README_FA.md` and `docs/IMAGE_TO_ELK_WORKFLOW_FA.md` in the downloadable package for the full setup and engineering workflow.
