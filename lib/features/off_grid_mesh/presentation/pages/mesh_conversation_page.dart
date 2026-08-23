import 'dart:async';

import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_active_conversation.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_group.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_marker.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_zone.dart';
import 'package:off_grid_mesh/init_dependencies.dart';
import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// 1:1 conversation with a single mesh node — text messages and recorded
/// voice notes, both carried over BLE -> HaLow -> BLE via the paired EdgeZ
/// radios. There is no live/streaming call here, only send-then-deliver
/// messages.
class MeshConversationPage extends StatefulWidget {
  const MeshConversationPage({super.key, required this.nodeNum});

  final int nodeNum;

  @override
  State<MeshConversationPage> createState() => _MeshConversationPageState();
}

class _MeshConversationPageState extends State<MeshConversationPage> {
  late final EdgezMeshSession _session;
  final _textController = TextEditingController();
  final _scrollController = ScrollController();
  bool _isRecording = false;
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    _session = serviceLocator<EdgezMeshSession>();
    _session.addListener(_onSessionChanged);
    MeshActiveConversation.currentNodeNum = widget.nodeNum;
  }

  void _onSessionChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (MeshActiveConversation.currentNodeNum == widget.nodeNum) {
      MeshActiveConversation.currentNodeNum = null;
    }
    _session.removeListener(_onSessionChanged);
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _sendText() async {
    final text = _textController.text.trim();
    if (text.isEmpty || _isSending) return;
    setState(() => _isSending = true);
    _textController.clear();
    try {
      await _session.sendTextMessage(toNode: widget.nodeNum, text: text);
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _toggleRecording() async {
    if (_isRecording) {
      setState(() => _isRecording = false);
      await _session.finishVoiceMessage(toNode: widget.nodeNum);
      return;
    }
    final started = await _session.startVoiceMessage();
    if (started && mounted) setState(() => _isRecording = true);
  }

  Future<void> _cancelRecording() async {
    if (!_isRecording) return;
    setState(() => _isRecording = false);
    await _session.cancelVoiceMessage();
  }

  Future<void> _startCall(BuildContext context) async {
    try {
      await _session.startVoiceCall(widget.nodeNum);
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not start call: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final node = _session.state.nodes[widget.nodeNum];
    final messages = (_session.state.conversations[widget.nodeNum] ?? const [])
        .where((m) =>
            !isMeshMarkerPayload(m.text) &&
            !isMeshZonePayload(m.text) &&
            !isMeshGroupTraffic(m.text))
        .toList();

    final callIdle = _session.state.voiceCall.isIdle;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          node?.resolvedDisplayName ?? 'Mesh node',
          style: GoogleFonts.poppins(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            icon: Icon(
              Icons.call,
              color: callIdle ? Colors.white : Colors.white30,
            ),
            tooltip: 'Voice call',
            onPressed: !callIdle ? null : () => _startCall(context),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: messages.isEmpty
                ? Center(
                    child: Text(
                      'No messages yet.',
                      style: GoogleFonts.poppins(color: Colors.white38),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      return _MessageBubble(
                        message: messages[index],
                        onPlayVoice: (message) => _session.playVoiceMessage(message),
                      );
                    },
                  ),
          ),
          _Composer(
            controller: _textController,
            isRecording: _isRecording,
            isSending: _isSending,
            isPublicChannel: node?.isPublicChannel ?? false,
            onSend: _sendText,
            onStartStopRecording: _toggleRecording,
            onCancelRecording: _cancelRecording,
            onOpenLiveTalk: () => unawaited(_startCall(context)),
          ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message, required this.onPlayVoice});

  final EdgezConversationMessage message;
  final void Function(EdgezConversationMessage message) onPlayVoice;

  @override
  Widget build(BuildContext context) {
    final mine = message.mine;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
        decoration: BoxDecoration(
          color: mine ? AppColors.secondaryGreen.withValues(alpha: 0.85) : const Color(0xFF1E2413),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (message.isVoice)
              InkWell(
                onTap: () => onPlayVoice(message),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.play_arrow, color: Colors.white, size: 20),
                    const SizedBox(width: 6),
                    Text(
                      '${(message.durationMs / 1000).toStringAsFixed(1)}s voice note',
                      style: GoogleFonts.poppins(color: Colors.white, fontSize: 13),
                    ),
                  ],
                ),
              )
            else
              Text(
                message.text,
                style: GoogleFonts.poppins(color: Colors.white, fontSize: 14),
              ),
            if (message.status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  message.status,
                  style: GoogleFonts.poppins(color: Colors.white60, fontSize: 10),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.isRecording,
    required this.isSending,
    required this.isPublicChannel,
    required this.onSend,
    required this.onStartStopRecording,
    required this.onCancelRecording,
    required this.onOpenLiveTalk,
  });

  final TextEditingController controller;
  final bool isRecording;
  final bool isSending;

  /// Public channels (the SDK's built-in talkgroups) are broadcast, live
  /// comms — "OpenMANET Comms" in the SDK vendor's own example — not the
  /// store-and-forward voice notes a 1:1 chat sends. So here the mic button
  /// opens the call screen's hold-to-talk instead of recording a note; see
  /// [onOpenLiveTalk].
  final bool isPublicChannel;
  final VoidCallback onSend;
  final VoidCallback onStartStopRecording;
  final VoidCallback onCancelRecording;
  final VoidCallback onOpenLiveTalk;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: [
            if (isRecording)
              IconButton(
                icon: const Icon(Icons.close, color: Colors.redAccent),
                onPressed: onCancelRecording,
                tooltip: 'Cancel recording',
              ),
            Expanded(
              child: isRecording
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(
                        'Recording…',
                        style: GoogleFonts.poppins(color: Colors.redAccent),
                      ),
                    )
                  : TextField(
                      controller: controller,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: 'Message over mesh…',
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true,
                        fillColor: const Color(0xFF1E2413),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      onSubmitted: (_) => onSend(),
                    ),
            ),
            const SizedBox(width: 6),
            IconButton(
              icon: Icon(
                isPublicChannel
                    ? Icons.campaign
                    : (isRecording ? Icons.stop_circle : Icons.mic),
                color: isRecording ? Colors.redAccent : Colors.white70,
              ),
              onPressed: isPublicChannel ? onOpenLiveTalk : onStartStopRecording,
              tooltip: isPublicChannel
                  ? 'Push to talk (OpenMANET Comms)'
                  : (isRecording ? 'Stop & send' : 'Record voice note'),
            ),
            IconButton(
              icon: isSending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.send, color: AppColors.secondaryGreen),
              onPressed: isSending || isRecording ? null : onSend,
              tooltip: 'Send',
            ),
          ],
        ),
      ),
    );
  }
}
