# imageToEplan — EPLAN P8 2022

## First-time setup

1. Clone/update this repository.
2. Run RESTORE_SOURCE.bat to verify the SHA-256 of the included imageToEplan_source_bundle.zip and extract the complete source tree.
3. Run SEND_TO_GIT.bat once to publish the expanded sources to main. Do not modify the tracked bootstrap ZIP.
4. Run RUN.bat only after source restoration.

## Implemented foundation

The source includes local image intake, FastAPI Jobs/model validation, an authenticated loopback Bridge, an EPLAN 2022 Add-in, and a browser UI for camera, files, ZIPs, and Windows folder selection. The EPLAN writer creates Circuit pages, symbol-backed functions, text and graphical lines from a reviewed engineering model.

## Current limitations

Automatic semantic recognition of electrical schematics from image pixels is not implemented. Native electrical Pin-to-Pin connection creation is also not implemented. Do not treat graphic lines as electrical connections. Selecting a folder of photos alone does not yet create a complete wired schematic.

The Add-in must be compiled and tested on the actual Windows installation with EPLAN Electric P8 2022 and its API DLLs. Python tests do not certify EPLAN runtime behavior.