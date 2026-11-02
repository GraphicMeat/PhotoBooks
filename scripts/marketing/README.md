# Store captures

How the App Store screenshots and app-preview clips get made. This repo only
holds the code that captures the app; images and recordings stay out of git.

| Step | Where |
| --- | --- |
| Capture the app (this file) | `scripts/marketing/`, `MarketingCaptureUITests`, `MarketingCaptureMacUITests` |
| Keep the raw captures | `~/Repos/AppStore/ColdRoll/PhotoBooks/captures/<locale>/raw/` (untracked) |
| Frame, caption and render | AppStore repo, `PhotoBooks/marketing/render/README.md` |
| Upload | AppStore repo, `PhotoBooks/APP_STORE_METADATA_RUNBOOK.md` |

## 1. Photos

Capture runs fill the simulators from `.marketing-photos/`. Copy the Unsplash set
from the AppStore repo (credits are in `CREDITS.csv` next to them):

```sh
mkdir -p .marketing-photos
cp ~/Repos/AppStore/PhotoBooks/marketing/photos/hero/*.jpg .marketing-photos/
```

Leave the folder untracked, not ignored: the mini job ships untracked files.
Never commit it, and remove it when you're done.

## 2. Capture

Runs on the Mac mini through the queue, never on a laptop. One locale takes a
while, so run a single locale first and look at it.

```sh
~/.claude/bin/testq ~/.claude/bin/minijob bash -c \
  'MARKETING_LOCALE=de-DE scripts/marketing/capture.sh out >&2; tar -C out -cf - .' > captures.tar
```

`MARKETING_DEVICES` picks the devices (default `iphone ipad duo`). Mac stills and
beats need `MARKETING_DEVICES=mac`; add `MARKETING_MAC_STILLS=0` to record only the
beats. The other settings are listed at the top of `capture.sh`. Locales: en-US
de-DE fr-FR es-ES it ja ko zh-Hans pt-BR.

## 3. Keep the result

```sh
root=~/Repos/AppStore/ColdRoll/PhotoBooks/captures/de-DE/raw
mkdir -p "$root" && tar -xf captures.tar -C "$root"
```

You get `<device>/<shot>.png` and `<beat>.mp4` for `iphone`, `ipad`, `duo-outer`,
`duo-inner` and `mac`, plus `logs/`. Look at the shots and read
`logs/` before going on: a run can finish with a wrong screen in a shot.

Then follow the render README in the AppStore repo. It turns `raw/` into the
framed screenshots and videos.

## Scripts

- `capture.sh`: runs the UI tests and takes each screenshot and recording they ask for.
- `prepare-photos.swift`: upscales the photos and stamps story-order capture dates. `capture.sh` calls it.
- `record-screen.py`, `cut-mac-beats.py`: record the Mac app and cut the recording into beats.
- `../duo/`: folds the iPhone Duo simulator.
