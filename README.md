# Off-Grid Mesh

Standalone Flutter app for EdgeZ mesh radios. The app uses
[`edgez_flutter_sdk: ^0.1.4`](https://pub.dev/packages/edgez_flutter_sdk) for
BLE-to-radio mesh discovery, text and voice messages, calls, location beacons,
driver import, and firmware updates.

The app structure and SDK initialization follow the
[EdgeZ Flutter SDK example](https://github.com/edgez-ai/flutter-sdk/tree/main/example):
`EdgezMeshSession`, `EdgezIdentityStore`, and `EdgezMeshConfig` are used as the
core integration points.

## Run

```sh
flutter pub get
flutter run
```

Configure the country, mesh ID, passphrase, and hop count from Mesh Settings.
A paired EdgeZ radio is required for live mesh communication. Maps require
connectivity to load map tiles, but local mesh state and cached conversations
remain available offline.

## Development

```sh
flutter analyze --no-fatal-infos
flutter test
```

The repository environment currently exposes `.git` as read-only. When Git
write access is available, create the requested development branch with:

```sh
git switch -c dev/off-grid-mesh
```
