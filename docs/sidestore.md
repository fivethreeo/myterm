# Building and sideloading MyTerm

## Install an IPA

1. Set up [SideStore](https://sidestore.io/).
2. Download **myterm-ios-sidestore-ipa** from a successful [GitHub Actions run](https://github.com/fivethreeo/myterm/actions/workflows/build-ios.yml). Unzip it.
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
python3 scripts/make_sidestore_source.py \
  --ipa build/MyTerm.ipa \
  --store-dir build/sidestore \
  --source-url http://192.168.1.50:8000/source.json

python3 scripts/serve_sidestore_source.py \
  --store-dir build/sidestore \
  --bind 192.168.1.50 \
  --port 8000
```

Open `http://192.168.1.50:8000/source.json` in Safari on the phone. If it loads, add that URL under **SideStore → Browse → Sources → +**.

- **Update:** Build with a higher number and rerun `make_sidestore_source.py`.
- **Keep serving over SSH:** Run the server in a dedicated tmux window. Ctrl+C stops it.
- **Host publicly:** Use HTTPS static hosting. Generate the source with its HTTPS URL, then upload the catalog, icon, and IPA together. Use HTTPS on your LAN too if the sideloader rejects HTTP.

## Add MyTerm to an existing WebEasy source

To add MyTerm to an existing WebEasy catalog:

```sh
python3 scripts/publish_to_webeasy.py \
  --store-dir ../webeasy/dev-host/public/store \
  --ipa build/MyTerm.ipa
```

Other apps are left alone. Rerun this command if WebEasy regenerates the catalog.
