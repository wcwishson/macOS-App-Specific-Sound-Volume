# Sound Master

Sound Master is a simple macOS app that lets you control:

- Your overall system volume
- The volume of each running app independently
- Which output device (speakers/headphones) is active

It lives in your menu bar so you can quickly adjust sound without opening System Settings.

## Who This Is For

If you just want apps to be louder/quieter individually and keep it simple, this app is for you.

## Download And Install

1. Open the [Releases](https://github.com/wcwishson/macOS-App-Specific-Sound-Volume/releases) page.
2. Download the latest `SoundMaster-...-macOS.zip`.
3. Unzip it.
4. Drag `SoundMaster.app` to your `Applications` folder.
5. Open `SoundMaster.app`.

If macOS warns that the app is from an unidentified developer, right-click the app, choose `Open`, then confirm.

## First Run Setup

On first launch, macOS may ask for permissions (microphone / automation / related audio permissions).  
Approve them so app-level volume control can work correctly.

## How To Use

1. Use **Master Volume** for overall system sound.
2. For each running app:
   - Keep **Follow Master** on to track the master slider
   - Turn it off and use a **Custom** slider for that app only
3. Use each app's mute button if you want to silence one app without muting everything.
4. Use the **Output** picker to switch audio devices.
5. Enable **Launch at Login** if you want Sound Master to start automatically.

## Everyday Tips

- Closing the main window does not quit the app. It keeps running in the menu bar.
- Left-click the menu bar icon to reopen the window.
- Right-click the menu bar icon for a quick `Quit Sound Master`.

## Requirements

- macOS 15.0 or later

## Build A Release Bundle (for maintainers)

Run:

```bash
./scripts/build_release_bundle.sh
```

This creates:

- `dist/SoundMaster-v<version>-build<build>-macOS.zip`
- `dist/SoundMaster-v<version>-build<build>-macOS.sha256`

