import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_local_cache.dart';
import 'package:off_grid_mesh/init_dependencies.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/foundation.dart';

/// Fallback mesh the radios ship provisioned against, used until the user
/// picks their own mesh ID/passphrase in Mesh settings.
const defaultMeshCountry = 'US';
const defaultMeshId = 'edgez';
const defaultMeshPassphrase = 'edgez123';
const defaultMeshMaxHop = 4;

/// Saved mesh join settings, or the shipped defaults — shared by every
/// screen that connects a radio, so they all resolve the same settings
/// right before a connect.
MeshJoinSettings resolveMeshJoinSettings(MeshLocalCache cache) {
  final saved = cache.readSettings();
  return (saved != null && saved.meshId.trim().isNotEmpty)
      ? saved
      : const MeshJoinSettings(
          countryCode: defaultMeshCountry,
          meshId: defaultMeshId,
          passphrase: defaultMeshPassphrase,
          maxHop: defaultMeshMaxHop,
        );
}

/// Pushes [settings] into the session as the active mesh config.
///
/// The SDK holds the most recent config and sends mesh initialization
/// automatically once the native layer reports the radio ready, so this has
/// to happen *before* connecting on every screen that can trigger a BLE
/// connect — otherwise a fast `ready` event races ahead of configuration and
/// the radio never joins the mesh. Missing this on one screen while another
/// has it is what let contacts show up from the phone UI but not the tablet
/// dashboard (or vice versa): both call the same `connectBle`, so both need
/// this first.
Future<void> applyMeshConfig(
  EdgezMeshSession session,
  MeshJoinSettings settings,
) async {
  final identity = await serviceLocator<EdgezIdentityStore>().getOrCreate();

  // The HaLow radio channel. Omitting these sends the SDK's "unset" 0/0 and
  // the radio never tunes to a real channel — units pair over BLE but never
  // see each other on the mesh, which surfaces as an empty contact list.
  //
  // Sourced from the SDK's own `EdgezBleConfigurationStore`, exactly as the
  // vendor example does (`example/lib/src/app.dart`), so the values persist
  // across launches and stay in step with the SDK's defaults (US, 1 MHz,
  // 902500 kHz).
  final bleConfigStore = EdgezBleConfigurationStore();
  final bleConfiguration = await bleConfigStore.load();
  final meshCountry = bleConfiguration.meshCountry;
  final bandwidthMhz = bleConfiguration.meshBandwidthMhz;
  final frequencyKhz = bleConfiguration.meshFrequencyKhz;

  // `shareLocation: true` alone doesn't put a location in the beacon — the
  // SDK doesn't sample GPS internally, the app has to supply it, exactly as
  // the vendor example's `_saveAppSettings` does. Without this every device
  // was broadcasting "I'm sharing my location" with no actual coordinates
  // attached, so nobody's marker ever appeared on anyone else's map even
  // though they showed up fine as a contact.
  EdgezLocation? location;
  try {
    location = await session.sdk.getBestKnownLocation();
  } catch (e) {
    debugPrint('⚠️ Could not read phone location for beacon: $e');
  }

  await session.initializeMesh(
    EdgezMeshConfig(
      countryCode: meshCountry,
      meshId: settings.meshId,
      passphrase: settings.passphrase,
      maxHop: settings.maxHop,
      meshBandwidthMhz: bandwidthMhz,
      meshFrequencyKhz: frequencyKhz,
      identity: identity,
      beacon: EdgezBeaconConfig(
        shareLocation: true,
        // Drives the SDK's own location-push timer, so this is how quickly a
        // teammate's marker moves on everyone else's map. 45s read as
        // "position isn't updating"; the SDK accepts 5-3600.
        intervalSeconds: 10,
        latitude: location?.latitude,
        longitude: location?.longitude,
        locationTimestampMs: location?.timestampMs ?? 0,
      ),
    ),
  );

  // Mirrors the example's `_persistMeshRadioSettings()`.
  await bleConfigStore.setMeshRadio(
    country: meshCountry,
    bandwidthMhz: bandwidthMhz,
    frequencyKhz: frequencyKhz,
  );

  debugPrint('📻 Mesh radio: $meshCountry '
      '${bandwidthMhz}MHz @ ${frequencyKhz}kHz  mesh=${settings.meshId}');
}
