import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Tests link speed/quality to a chosen mesh peer. Peer-to-peer: the
/// sending side reports its own upload progress via a callback, while the
/// *result* (bits/sec, packet loss) is computed by the SDK from the peer's
/// response and surfaces reactively on `session.state.linkStats[peerNode]`.
class MeshSpeedTestPage extends StatefulWidget {
  const MeshSpeedTestPage({super.key, required this.session});

  final EdgezMeshSession session;

  @override
  State<MeshSpeedTestPage> createState() => _MeshSpeedTestPageState();
}

class _MeshSpeedTestPageState extends State<MeshSpeedTestPage> {
  int? _selectedNodeNum;
  int _hop = 0;
  bool _testing = false;
  int _sentBytes = 0;
  int _totalBytes = EdgezMeshSdk.speedTestBytes;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.session.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _startSpeedTest() async {
    if (_testing || _selectedNodeNum == null) return;
    setState(() {
      _testing = true;
      _sentBytes = 0;
      _totalBytes = EdgezMeshSdk.speedTestBytes;
      _error = null;
    });
    try {
      await widget.session.sendSpeedTest(
        toNode: _selectedNodeNum!,
        hop: _hop,
        onProgress: (sent, total) {
          if (mounted) setState(() { _sentBytes = sent; _totalBytes = total; });
        },
      );
    } catch (e) {
      if (mounted) setState(() => _error = 'Speed test failed: $e');
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  String _formatBitRate(double bitsPerSecond) {
    if (bitsPerSecond >= 1e6) return '${(bitsPerSecond / 1e6).toStringAsFixed(2)} Mbps';
    if (bitsPerSecond >= 1e3) return '${(bitsPerSecond / 1e3).toStringAsFixed(1)} kbps';
    return '${bitsPerSecond.toStringAsFixed(0)} bps';
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.session.state;
    final nodes = state.sortedNodes.where((n) => n.opensConversation).toList();
    final selected = _selectedNodeNum;
    final linkStats = selected != null ? state.linkStats[selected] : null;
    final canTest = selected != null &&
        state.connection != EdgezConnectionType.none &&
        !_testing;
    final percent = _totalBytes > 0 ? (_sentBytes / _totalBytes * 100).clamp(0, 100) : 0.0;
    final sentKiB = (_sentBytes / 1024).toStringAsFixed(0);
    final totalMiB = (_totalBytes / (1024 * 1024)).toStringAsFixed(1);

    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text('Speed Test',
            style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600)),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('TARGET NODE',
              style: GoogleFonts.poppins(
                  color: Colors.white38, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.8)),
          const SizedBox(height: 8),
          if (nodes.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text('No reachable contacts yet.',
                  style: GoogleFonts.poppins(color: Colors.white38, fontSize: 13)),
            )
          else
            Container(
              decoration: BoxDecoration(
                color: const Color(0xFF14180A),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white24),
              ),
              child: Column(
                children: nodes.map((node) {
                  final isSelected = _selectedNodeNum == node.nodeNum;
                  return RadioListTile<int>(
                    value: node.nodeNum,
                    groupValue: _selectedNodeNum,
                    onChanged: _testing ? null : (v) => setState(() => _selectedNodeNum = v),
                    activeColor: AppColors.secondaryGreen,
                    title: Text(node.resolvedDisplayName,
                        style: GoogleFonts.poppins(
                            color: Colors.white, fontSize: 14, fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal)),
                  );
                }).toList(),
              ),
            ),
          const SizedBox(height: 20),
          Text('HOP COUNT',
              style: GoogleFonts.poppins(
                  color: Colors.white38, fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.8)),
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(
            initialValue: _hop,
            dropdownColor: const Color(0xFF14180A),
            style: GoogleFonts.poppins(color: Colors.white, fontSize: 14),
            decoration: InputDecoration(
              filled: true,
              fillColor: const Color(0xFF14180A),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Colors.white24)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: AppColors.secondaryGreen)),
            ),
            items: const [
              DropdownMenuItem(value: 0, child: Text('Auto')),
              DropdownMenuItem(value: 1, child: Text('1 hop')),
              DropdownMenuItem(value: 2, child: Text('2 hops')),
              DropdownMenuItem(value: 3, child: Text('3 hops')),
            ],
            onChanged: _testing ? null : (v) => setState(() => _hop = v ?? 0),
          ),
          const SizedBox(height: 24),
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
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: canTest ? _startSpeedTest : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.secondaryGreen,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              icon: _testing
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          value: percent / 100, strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.speed, color: Colors.white),
              label: Text(
                _testing
                    ? 'Speed test ${percent.toStringAsFixed(0)}% · $sentKiB KiB / $totalMiB MiB'
                    : 'Speed test (2 MiB)',
                style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF14180A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white24),
            ),
            child: Text(
              linkStats == null
                  ? 'Speed: — · Packet loss: —'
                  : 'Speed: ${_formatBitRate(linkStats.bitsPerSecond)} · '
                      'Packet loss: ${linkStats.packetLossPercent.toStringAsFixed(2)}%',
              style: GoogleFonts.poppins(color: Colors.white70, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}
