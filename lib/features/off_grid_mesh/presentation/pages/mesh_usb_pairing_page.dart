import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

/// Pairs the radio over USB (wired) instead of BLE. An alternative
/// transport, not a replacement — [EdgezMeshSession] owns exactly one
/// physical transport at a time, so connecting here disconnects any active
/// BLE link the same way pairing a new BLE device would.
class MeshUsbPairingPage extends StatefulWidget {
  const MeshUsbPairingPage({super.key, required this.session});

  final EdgezMeshSession session;

  @override
  State<MeshUsbPairingPage> createState() => _MeshUsbPairingPageState();
}

class _MeshUsbPairingPageState extends State<MeshUsbPairingPage> {
  final _configStore = EdgezBleConfigurationStore();

  List<EdgezUsbDevice> _devices = [];
  int? _selectedDeviceId;
  int _persistedVendorId = 0;
  int _persistedProductId = 0;
  bool _refreshing = false;
  bool _connecting = false;
  bool _waitingForPermission = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    widget.session.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _bootstrap() async {
    final config = await _configStore.load();
    _persistedVendorId = config.usbVendorId;
    _persistedProductId = config.usbProductId;
    await _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _refreshing = true;
      _error = null;
    });
    try {
      final devices = await widget.session.sdk.listUsbDevices();
      if (mounted) {
        setState(() {
          _devices = devices;
          final match = devices.where(
            (d) => d.vendorId == _persistedVendorId && d.productId == _persistedProductId,
          );
          if (_persistedVendorId != 0 && match.isNotEmpty) {
            _selectedDeviceId = match.first.id;
          }
        });
      }
    } on MissingPluginException {
      if (mounted) {
        setState(() => _error = 'Rebuild the app to enable USB support (native code changed).');
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not list USB devices: $e');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _connect(EdgezUsbDevice device) async {
    setState(() {
      _connecting = true;
      _waitingForPermission = true;
      _error = null;
      _selectedDeviceId = device.id;
    });
    try {
      await _configStore.saveSelectedUsbDevice(device);
      await _configStore.setPreferredTransport(EdgezPreferredTransport.usb);
      await widget.session.connectUsb(device);
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = _messageFor(e.code));
    } catch (e) {
      if (mounted) setState(() => _error = 'USB connection failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _connecting = false;
          _waitingForPermission = false;
        });
      }
    }
  }

  String _messageFor(String code) {
    switch (code) {
      case 'usb_device_missing':
        return 'Compatible ESP32-S3 USB device not found. Check the cable/adapter.';
      case 'usb_permission_pending':
        return 'A USB permission request is already in progress.';
      case 'usb_permission_denied':
        return 'USB permission was denied. Reconnect the cable and try again.';
      case 'usb_connect_failed':
        return 'The device did not respond. Try unplugging and reconnecting.';
      case 'usb_connection_cancelled':
        return 'Connection cancelled.';
      default:
        return 'USB connection failed ($code).';
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.session.state;
    final connected = state.connection == EdgezConnectionType.usb;
    final usbStats = state.usbLinkStats;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        title: Text('USB Pairing',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            icon: _refreshing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.refresh),
            tooltip: 'Refresh USB devices',
            onPressed: _refreshing ? null : _refresh,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF14180A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: connected ? AppColors.secondaryGreen : Colors.white24),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(connected ? Icons.usb : Icons.usb_off,
                        color: connected ? AppColors.secondaryGreen : Colors.white38, size: 18),
                    const SizedBox(width: 8),
                    Text(
                      _waitingForPermission
                          ? 'Waiting for USB permission…'
                          : _connecting
                              ? 'Connecting…'
                              : connected
                                  ? 'USB connected'
                                  : 'Not connected over USB',
                      style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(state.statusLine, style: GoogleFonts.poppins(color: Colors.white60, fontSize: 12)),
                if (connected) ...[
                  const SizedBox(height: 6),
                  Text(
                    usbStats.bidirectional
                        ? 'USB ping/pong OK · RTT ${usbStats.rttMs} ms · '
                            'phone→device ${usbStats.receivedPongs}/${usbStats.sentPings} · '
                            'device→phone ${usbStats.receivedPings}'
                        : 'Testing USB in both directions… sent ${usbStats.sentPings}, '
                            'pongs ${usbStats.receivedPongs}, device pings ${usbStats.receivedPings}, '
                            'timeouts ${usbStats.timeouts}',
                    style: GoogleFonts.poppins(color: Colors.white38, fontSize: 11),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
          if (_error != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(_error!, style: GoogleFonts.poppins(color: Colors.redAccent, fontSize: 12)),
            ),
            const SizedBox(height: 16),
          ],
          Text('USB DEVICES',
              style: GoogleFonts.poppins(
                  color: Colors.white38, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.8)),
          const SizedBox(height: 8),
          if (_devices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text('No USB devices attached. Connect with a USB OTG cable.',
                  style: GoogleFonts.poppins(color: Colors.white38, fontSize: 13)),
            )
          else
            ...(_devices.map((device) {
              final selected = _selectedDeviceId == device.id;
              return Card(
                color: const Color(0xFF14180A),
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: const Icon(Icons.usb, color: AppColors.secondaryGreen),
                  title: Text(device.label,
                      style: GoogleFonts.poppins(color: Colors.white, fontSize: 14)),
                  subtitle: Text(
                    device.transport == 'tinyusb-cdc-uart'
                        ? 'TinyUSB CDC · mobile ping/pong on data port 0'
                        : 'High-speed wired transport',
                    style: GoogleFonts.poppins(color: Colors.white38, fontSize: 11),
                  ),
                  trailing: selected
                      ? const Icon(Icons.check_circle, color: AppColors.secondaryGreen)
                      : null,
                  onTap: _connecting ? null : () => _connect(device),
                ),
              );
            })),
        ],
      ),
    );
  }
}
