# Notch Mirror

A quick camera and microphone check from your MacBook’s notch.

![Illustration of the Notch Mirror popup and mic meter](docs/demo.svg)

Click the notch or the menu bar icon to open a resizable mirror. The mic meter starts automatically and follows the macOS input by default. Use the control bar to switch devices or hide the menu bar icon. Closing the mirror releases both devices.

## Run locally

Build from source on macOS 14 or later with Apple’s Swift toolchain.

```sh
make run
```

Allow Camera and Microphone access the first time you open the mirror.
