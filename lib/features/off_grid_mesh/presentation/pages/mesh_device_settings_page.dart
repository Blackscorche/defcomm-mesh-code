import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

const _markerColors = ['blue', 'green', 'red', 'orange', 'yellow'];

/// Full device settings for the paired SignalX (EdgeZ) radio — separate
/// from the mesh join settings (country/mesh ID/passphrase/hop count),
/// which only configure this phone's own connection. These settings are
/// read from and written to the radio itself via [EdgezMeshSession.
/// requestDeviceSettings]/[EdgezMeshSession.sendDeviceSettings].
class MeshDeviceSettingsPage extends StatefulWidget {
  const MeshDeviceSettingsPage({super.key, required this.session});

  final EdgezMeshSession session;

  @override
  State<MeshDeviceSettingsPage> createState() => _MeshDeviceSettingsPageState();
}

class _MeshDeviceSettingsPageState extends State<MeshDeviceSettingsPage> {
  final _userNameController = TextEditingController();
  final _beaconIntervalController = TextEditingController(text: '30');
  final _geoFenceNameController = TextEditingController();
  final _geoIndexController = TextEditingController(text: '0');
  final _deviceTypeController = TextEditingController(text: 'relay');
  final _upstreamWifiSsidController = TextEditingController();
  final _upstreamWifiPassphraseController = TextEditingController();
  final _uartI2cSensorTypeController = TextEditingController();
  final _rs485SensorTypeController = TextEditingController();

  String _marker = 'green';
  bool _shareLocation = false;
  bool _sleepModeEnabled = false;
  bool _saving = false;
  bool _requesting = false;
  bool _provisioning = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
    _applyFromDevice(widget.session.state.deviceSettings);
    unawaited(_requestFromDevice());
  }

  @override
  void dispose() {
    // Never leave the radio stuck in provisioning because the user backed out.
    _finishProvisioning();
    widget.session.removeListener(_onChanged);
    _userNameController.dispose();
    _beaconIntervalController.dispose();
    _geoFenceNameController.dispose();
    _geoIndexController.dispose();
    _deviceTypeController.dispose();
    _upstreamWifiSsidController.dispose();
    _upstreamWifiPassphraseController.dispose();
    _uartI2cSensorTypeController.dispose();
    _rs485SensorTypeController.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    _applyFromDevice(widget.session.state.deviceSettings);
  }

  void _applyFromDevice(EdgezDeviceSettings? settings) {
    if (settings == null) return;
    setState(() {
      _userNameController.text = settings.userName;
      _beaconIntervalController.text = '${settings.beaconIntervalSeconds}';
      _geoFenceNameController.text = settings.geoFenceName;
      _geoIndexController.text = '${settings.geoIndex}';
      _deviceTypeController.text = settings.deviceType;
      _upstreamWifiSsidController.text = settings.upstreamWifiSsid;
      _upstreamWifiPassphraseController.text = settings.upstreamWifiPassphrase;
      _uartI2cSensorTypeController.text = settings.uartI2cSensorType;
      _rs485SensorTypeController.text = settings.rs485SensorType;
      _marker = _markerColors.contains(settings.marker) ? settings.marker : 'green';
      _shareLocation = settings.shareLocation;
      _sleepModeEnabled = settings.sleepModeEnabled;
    });
  }

  /// Waits for [test] to hold on the session state, or gives up after
  /// [timeout]. Device responses arrive as state updates, not futures.
  Future<bool> _waitForState(
    bool Function(EdgezMeshState state) test, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (test(widget.session.state)) return true;
    final completer = Completer<bool>();
    void listener() {
      if (!completer.isCompleted && test(widget.session.state)) {
        completer.complete(true);
      }
    }

    widget.session.addListener(listener);
    try {
      return await completer.future.timeout(timeout, onTimeout: () => false);
    } finally {
      widget.session.removeListener(listener);
    }
  }

  /// Reads the radio's settings through the SDK's documented provisioning
  /// sequence: enter provisioning, authorize the session, wait for the device
  /// licence to come back authorized, and only then ask for settings. Firmware
  /// can ignore a settings request that arrives before authorization, which is
  /// why the licence gate is not optional.
  Future<void> _requestFromDevice() async {
    setState(() {
      _requesting = true;
      _error = null;
    });
    try {
      widget.session.beginProvisioning();
      _provisioning = true;

      await widget.session.authorizeSession();
      final authorized = await _waitForState(
        (s) => s.status?.licenseStatus.isAuthorized == true,
      );
      if (!authorized) {
        final label = widget.session.state.status?.licenseStatus.label ??
            'License status unknown';
        if (mounted) setState(() => _error = 'Device not authorized — $label');
        return;
      }

      await widget.session.requestDeviceSettings();
      await _waitForState((s) => s.deviceSettings != null);
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Could not read settings from the radio: $e');
      }
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  /// Leaves provisioning mode. Safe to call more than once.
  void _finishProvisioning() {
    if (!_provisioning) return;
    _provisioning = false;
    try {
      widget.session.endProvisioning();
    } catch (_) {
      // Nothing useful to do if the radio already dropped.
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final existing = widget.session.state.deviceSettings;
      final settings = EdgezDeviceSettings(
        deviceModeEnabled: existing?.deviceModeEnabled ?? false,
        meshId: existing?.meshId ?? '',
        shareLocation: _shareLocation,
        userName: _userNameController.text.trim(),
        marker: _marker,
        beaconIntervalSeconds: int.tryParse(_beaconIntervalController.text.trim()) ?? 30,
        maxHop: existing?.maxHop ?? 0,
        latitude: existing?.latitude,
        longitude: existing?.longitude,
        geoFenceName: _geoFenceNameController.text.trim(),
        geoIndex: int.tryParse(_geoIndexController.text.trim()) ?? 0,
        uartI2cSensorType: _uartI2cSensorTypeController.text.trim(),
        rs485SensorType: _rs485SensorTypeController.text.trim(),
        passphrase: existing?.passphrase ?? '',
        upstreamWifiSsid: _upstreamWifiSsidController.text.trim(),
        upstreamWifiPassphrase: _upstreamWifiPassphraseController.text.trim(),
        beaconUnicast: existing?.beaconUnicast ?? 0,
        deviceType: _deviceTypeController.text.trim().isEmpty
            ? 'relay'
            : _deviceTypeController.text.trim(),
        sleepModeEnabled: _sleepModeEnabled,
        meshFrequencyKhz: existing?.meshFrequencyKhz ?? 0,
        meshBandwidthMhz: existing?.meshBandwidthMhz ?? 0,
        userIdHigh: existing?.userIdHigh ?? 0,
        userIdLow: existing?.userIdLow ?? 0,
        userPublicKey: existing?.userPublicKey ?? const <int>[],
        userPrivateKey: existing?.userPrivateKey ?? const <int>[],
      );
      await widget.session.sendDeviceSettings(settings);
      // Step 8 of the documented flow — leave provisioning once written.
      _finishProvisioning();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Device settings sent.')),
      );
    } catch (e) {
      setState(() => _error = 'Could not save settings: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          'Device Settings',
          style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            icon: _requesting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.refresh, color: Colors.white),
            tooltip: 'Refresh from device',
            onPressed: _requesting ? null : _requestFromDevice,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _label('Identity'),
          _field('Display name', _userNameController),
          const SizedBox(height: 12),
          _label('Marker color'),
          Wrap(
            spacing: 8,
            children: _markerColors.map((color) {
              final selected = _marker == color;
              return ChoiceChip(
                label: Text(color),
                selected: selected,
                onSelected: (_) => setState(() => _marker = color),
                selectedColor: AppColors.secondaryGreen,
                backgroundColor: const Color(0xFF14180A),
                labelStyle: TextStyle(color: selected ? Colors.white : Colors.white54),
              );
            }).toList(),
          ),
          const SizedBox(height: 20),
          _label('Location & geofence'),
          SwitchListTile(
            value: _shareLocation,
            onChanged: (v) => setState(() => _shareLocation = v),
            title: Text('Share my location', style: GoogleFonts.poppins(color: Colors.white)),
            activeThumbColor: AppColors.secondaryGreen,
            contentPadding: EdgeInsets.zero,
          ),
          _field('Beacon interval (seconds)', _beaconIntervalController, isNumber: true),
          const SizedBox(height: 8),
          _field('Geofence zone name', _geoFenceNameController),
          const SizedBox(height: 8),
          _field('Geofence zone index', _geoIndexController, isNumber: true),
          const SizedBox(height: 20),
          _label('Device behavior'),
          _field('Device type (relay/user/…)', _deviceTypeController),
          const SizedBox(height: 8),
          SwitchListTile(
            value: _sleepModeEnabled,
            onChanged: (v) => setState(() => _sleepModeEnabled = v),
            title: Text('Sleep mode', style: GoogleFonts.poppins(color: Colors.white)),
            activeThumbColor: AppColors.secondaryGreen,
            contentPadding: EdgeInsets.zero,
          ),
          const SizedBox(height: 20),
          _label('Upstream Wi-Fi bridge'),
          _field('SSID', _upstreamWifiSsidController),
          const SizedBox(height: 8),
          _field('Passphrase', _upstreamWifiPassphraseController, obscure: true),
          const SizedBox(height: 20),
          _label('Sensor connectors'),
          _field('UART/I2C sensor type', _uartI2cSensorTypeController),
          const SizedBox(height: 8),
          _field('RS-485 sensor type', _rs485SensorTypeController),
          const SizedBox(height: 24),
          if (_error != null) ...[
            Text(_error!, style: GoogleFonts.poppins(color: Colors.redAccent, fontSize: 12)),
            const SizedBox(height: 12),
          ],
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _saving ? null : _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.secondaryGreen,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Text(
                      'Save to device',
                      style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text.toUpperCase(),
          style: GoogleFonts.poppins(
            color: Colors.white38,
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
          ),
        ),
      );

  Widget _field(
    String label,
    TextEditingController controller, {
    bool obscure = false,
    bool isNumber = false,
  }) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: isNumber ? TextInputType.number : TextInputType.text,
      style: const TextStyle(color: Colors.white),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: Colors.white54),
        enabledBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: Colors.white24),
        ),
        focusedBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: AppColors.secondaryGreen),
        ),
      ),
    );
  }
}
