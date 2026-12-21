# Notch Mirror

A quick camera and microphone check from your MacBook’s notch.

![Illustration of the Notch Mirror popup and mic meter](docs/demo.svg)

Click the notch or the menu bar icon to open a mirrored preview. The window fits the camera’s aspect ratio and stays proportional when you resize it. Use **Check mic** for a live input meter, or hide the menu bar icon from the gear menu.

## Run locally

Requires macOS 14 or later and Apple’s Swift toolchain.

```sh
make run
```

The app asks for Camera access when you open the mirror and Microphone access when you start a mic check. Closing the window releases both capture sessions.
