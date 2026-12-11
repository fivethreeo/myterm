# Building and sideloading MyTerm

## Install an IPA

1. Set up [SideStore](https://sidestore.io/).
2. Build the IPA locally (preferred), or download and unzip **myterm-ios-sidestore-ipa** from a successful [GitHub Actions run](https://github.com/fivethreeo/myterm/actions/workflows/build-ios.yml).
3. Move `MyTerm.ipa` to Files. In SideStore, select it under **My Apps → +** to sign and install it.

## Build the unsigned IPA on macOS

From the repository root on macOS with Xcode 26+:

```sh
sh scripts/build_ipa.sh 1
```

The unsigned IPA is `build/MyTerm.ipa`. Increase the build number (`1` in the example) for each release. Actions runs the same script.

## Create and serve a standalone source

Use Python 3.9+. Replace `192.168.1.50` with your computer's LAN IP. Connect the phone to the same network and allow TCP port 8000.

```sh
python3 scripts/publish_ipa.py \
  --build-number 1 \
  --store-dir build/sidestore \
  --source-url http://192.168.1.50:8000/source.json

python3 scripts/serve_sidestore_source.py \
  --store-dir build/sidestore \
  --bind 192.168.1.50 \
  --port 8000
```

Open `http://192.168.1.50:8000/source.json` in Safari on the phone. If it loads, add that URL under **SideStore → Browse → Sources → +**.

- **Update:** Rerun `publish_ipa.py` with a higher build number.
- **Keep serving over SSH:** Run the server in a dedicated tmux window. Ctrl+C stops it.
- **Host publicly:** Use HTTPS static hosting. Generate the source with its HTTPS URL, then upload the catalog, icon, and IPA together. Use HTTPS on your LAN too if the sideloader rejects HTTP.

## Publish a GitHub build instead

Install `gh` and run `gh auth login`. Replace `--build-number 1` with `--github` to download the latest successful build on `main`, or use `--github RUN_ID` to pick one. This does not start a build.

## Add MyTerm to an existing WebEasy source

To add MyTerm to an existing WebEasy catalog:

```sh
python3 scripts/publish_ipa.py \
  --build-number 1 \
  --webeasy \
  --store-dir ../webeasy/dev-host/public/store
```

Other apps are left alone. Rerun this command if WebEasy regenerates the catalog.

Already have an IPA? Pass it to `make_sidestore_source.py` or `publish_to_webeasy.py` with `--ipa`.
