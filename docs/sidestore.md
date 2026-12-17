# Building and sideloading MyTerm

## Install an IPA

1. Set up [SideStore](https://sidestore.io/).
2. Build the IPA locally (preferred), or download and unzip **myterm-ios-sidestore-ipa** from a successful [GitHub Actions run](https://github.com/fivethreeo/myterm/actions/workflows/build-ios.yml).
3. Move `MyTerm.ipa` to Files. In SideStore, select it under **My Apps → +** to sign and install it.

Keep the MyTerm Share extension and its App Group when sideloading to use **Share → MyTerm**. The widget extension is only needed for SSH connection status on the Lock Screen.

## Build the sideload IPA on macOS

From the repository root on macOS with Xcode 26+:

```sh
sh scripts/build_ipa.sh 1
```

The IPA is `build/MyTerm.ipa`. It's ad hoc signed to preserve the App Group entitlement for SideStore to re-sign; it isn't an App Store submission. Increase the build number (`1` in the example) for each release. Actions runs the same script.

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

Install `gh` and run `gh auth login`. Replace `--build-number 1` with `--github` to start a build on `main`. The script waits for that run and publishes its IPA only if the build succeeds.

To publish without starting a build, use `--github latest` or `--github RUN_ID`.

Already have an IPA? Use `make_sidestore_source.py` with `--ipa`, `--store-dir`, and `--source-url`.
