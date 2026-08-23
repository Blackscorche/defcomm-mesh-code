import 'dart:async';

import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:off_grid_mesh/core/theme/app_colors.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_group.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/data/mesh_group_store.dart';
import 'package:off_grid_mesh/features/off_grid_mesh/presentation/widgets/mesh_push_to_talk_button.dart';

/// Group list: create a group, open one, or delete it.
class MeshGroupsPage extends StatefulWidget {
  const MeshGroupsPage({
    super.key,
    required this.session,
    required this.store,
  });

  final EdgezMeshSession session;
  final MeshGroupStore store;

  @override
  State<MeshGroupsPage> createState() => _MeshGroupsPageState();
}

class _MeshGroupsPageState extends State<MeshGroupsPage> {
  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.store.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _createGroup() async {
    final result = await showDialog<(String, List<int>)>(
      context: context,
      builder: (_) => _GroupEditorDialog(session: widget.session),
    );
    if (result == null || !mounted) return;
    await widget.store.createGroup(name: result.$1, memberNodeNums: result.$2);
  }

  @override
  Widget build(BuildContext context) {
    final groups = widget.store.groups;
    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        title: Text('Mesh Groups',
            style: GoogleFonts.poppins(
                color: Colors.white, fontWeight: FontWeight.w600)),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.secondaryGreen,
        onPressed: _createGroup,
        icon: const Icon(Icons.group_add, color: Colors.white),
        label: Text('New group',
            style: GoogleFonts.poppins(color: Colors.white)),
      ),
      body: groups.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  'No groups yet.\nCreate one to message or talk to several '
                  'contacts at once.',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.poppins(color: Colors.white54),
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: groups.length,
              separatorBuilder: (_, __) =>
                  const Divider(color: Colors.white12, height: 1),
              itemBuilder: (_, i) {
                final group = groups[i];
                final reachable = widget.store.membersOf(group).length;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFF243808),
                    child: Icon(Icons.groups, color: Colors.white, size: 20),
                  ),
                  title: Text(group.name,
                      style: GoogleFonts.poppins(
                          color: Colors.white, fontSize: 14)),
                  subtitle: Text(
                    '$reachable of ${group.memberNodeNums.length} members on mesh',
                    style: GoogleFonts.poppins(
                        color: Colors.white38, fontSize: 11),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline,
                        color: Colors.white38),
                    onPressed: () => widget.store.deleteGroup(group.id),
                  ),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => MeshGroupChatPage(
                        session: widget.session,
                        store: widget.store,
                        groupId: group.id,
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

/// Create/edit dialog — name plus member selection.
class _GroupEditorDialog extends StatefulWidget {
  const _GroupEditorDialog({required this.session});

  final EdgezMeshSession session;

  @override
  State<_GroupEditorDialog> createState() => _GroupEditorDialogState();
}

class _GroupEditorDialogState extends State<_GroupEditorDialog> {
  final _nameController = TextEditingController();
  final Set<int> _selected = {};

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Only user-like nodes: the SDK rejects conversation messages to relays
    // and sensors, so offering them would create groups that half-fail.
    final candidates = widget.session.state.sortedNodes
        .where((n) => n.opensConversation)
        .toList(growable: false);

    return AlertDialog(
      backgroundColor: const Color(0xFF14180A),
      title: Text('New group',
          style: GoogleFonts.poppins(
              color: Colors.white, fontWeight: FontWeight.w600, fontSize: 16)),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _nameController,
              autofocus: true,
              style: GoogleFonts.poppins(color: Colors.white, fontSize: 14),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Group name',
                hintStyle:
                    GoogleFonts.poppins(color: Colors.white38, fontSize: 13),
                filled: true,
                fillColor: const Color(0xFF0B0F05),
                contentPadding: const EdgeInsets.all(12),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Colors.white24),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: AppColors.secondaryGreen),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text('MEMBERS (${_selected.length})',
                style: GoogleFonts.poppins(
                    color: Colors.white38,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8)),
            const SizedBox(height: 6),
            Flexible(
              child: candidates.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text('No contacts on the mesh yet.',
                          style: GoogleFonts.poppins(
                              color: Colors.white38, fontSize: 12)),
                    )
                  : ListView(
                      shrinkWrap: true,
                      children: candidates
                          .map((n) => CheckboxListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                activeColor: AppColors.secondaryGreen,
                                value: _selected.contains(n.nodeNum),
                                title: Text(n.resolvedDisplayName,
                                    style: GoogleFonts.poppins(
                                        color: Colors.white, fontSize: 13)),
                                onChanged: (checked) => setState(() {
                                  if (checked == true) {
                                    _selected.add(n.nodeNum);
                                  } else {
                                    _selected.remove(n.nodeNum);
                                  }
                                }),
                              ))
                          .toList(),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancel',
              style: GoogleFonts.poppins(color: Colors.white54)),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.secondaryGreen,
            disabledBackgroundColor:
                AppColors.secondaryGreen.withValues(alpha: 0.3),
          ),
          onPressed: _nameController.text.trim().isEmpty || _selected.isEmpty
              ? null
              : () => Navigator.pop(
                  context, (_nameController.text.trim(), _selected.toList())),
          child: const Text('Create'),
        ),
      ],
    );
  }
}

/// Group thread with text and a hold-to-talk button.
class MeshGroupChatPage extends StatefulWidget {
  const MeshGroupChatPage({
    super.key,
    required this.session,
    required this.store,
    required this.groupId,
  });

  final EdgezMeshSession session;
  final MeshGroupStore store;
  final String groupId;

  @override
  State<MeshGroupChatPage> createState() => _MeshGroupChatPageState();
}

class _MeshGroupChatPageState extends State<MeshGroupChatPage> {
  final _controller = TextEditingController();
  bool _sending = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onChanged);
    // Opening a thread is how a group becomes "the group you're in", which is
    // what the floating map PTT transmits to.
    unawaited(widget.store.setActiveGroup(widget.groupId));
  }

  @override
  void dispose() {
    widget.store.removeListener(_onChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  MeshGroup? get _group {
    for (final g in widget.store.groups) {
      if (g.id == widget.groupId) return g;
    }
    return null;
  }

  Future<void> _sendText() async {
    final group = _group;
    final text = _controller.text.trim();
    if (group == null || text.isEmpty) return;
    _controller.clear();
    setState(() => _sending = true);
    final count = await widget.store.sendGroupText(group, text);
    if (!mounted) return;
    setState(() {
      _sending = false;
      _status = count == 0 ? 'No members reachable' : 'Sent to $count';
    });
  }

  /// The PTT button owns the transmitting state now; these just drive the
  /// store and the status line.
  Future<bool> _startTalking() async {
    final group = _group;
    if (group == null) return false;
    final started = await widget.store.startPushToTalk();
    if (mounted) {
      setState(() => _status = started ? 'Recording…' : 'Microphone unavailable');
    }
    return started;
  }

  Future<void> _stopTalking({required bool send}) async {
    final group = _group;
    if (!send || group == null) {
      await widget.store.cancelPushToTalk();
      if (mounted) setState(() => _status = 'Cancelled');
      return;
    }
    if (mounted) setState(() => _status = 'Sending…');
    final count = await widget.store.finishPushToTalk(group);
    if (!mounted) return;
    setState(() => _status =
        count == 0 ? 'Nothing sent' : 'Voice sent to $count member(s)');
  }

  @override
  Widget build(BuildContext context) {
    final group = _group;
    if (group == null) {
      return const Scaffold(
        backgroundColor: Color(0xFF0B0F05),
        body: Center(child: Text('Group deleted')),
      );
    }
    final messages = widget.store.messagesFor(group.id);
    final reachable = widget.store.membersOf(group).length;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0F05),
      appBar: AppBar(
        backgroundColor: AppColors.tertiaryGreen,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(group.name,
                style: GoogleFonts.poppins(
                    color: Colors.white, fontWeight: FontWeight.w600, fontSize: 15)),
            Text('$reachable of ${group.memberNodeNums.length} on mesh',
                style: GoogleFonts.poppins(
                    color: Colors.white70, fontSize: 11)),
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: messages.isEmpty
                ? Center(
                    child: Text('No group messages yet.',
                        style: GoogleFonts.poppins(color: Colors.white38)),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: messages.length,
                    itemBuilder: (_, i) {
                      final m = messages[i];
                      final mine = m.fromNodeNum == 0;
                      return Align(
                        alignment:
                            mine ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          constraints: const BoxConstraints(maxWidth: 320),
                          decoration: BoxDecoration(
                            color: mine
                                ? AppColors.secondaryGreen
                                : const Color(0xFF14180A),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (!mine)
                                Text(m.fromDisplayName,
                                    style: GoogleFonts.poppins(
                                        color: AppColors.secondaryGreen,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600)),
                              Text(m.text,
                                  style: GoogleFonts.poppins(
                                      color: Colors.white, fontSize: 14)),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(_status!,
                  style: GoogleFonts.poppins(
                      color: Colors.white38, fontSize: 11)),
            ),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            color: const Color(0xFF10160A),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    style:
                        GoogleFonts.poppins(color: Colors.white, fontSize: 14),
                    onSubmitted: (_) => _sendText(),
                    decoration: InputDecoration(
                      hintText: 'Message the group',
                      hintStyle: GoogleFonts.poppins(
                          color: Colors.white38, fontSize: 13),
                      filled: true,
                      fillColor: const Color(0xFF0B0F05),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(20),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: const Icon(Icons.send, color: Colors.white),
                  onPressed: _sending ? null : _sendText,
                ),
                // Same control as the floating map PTT — press-to-talk with no
                // long-press delay, so the first word isn't clipped.
                MeshPushToTalkButton(
                  size: 56,
                  showTimer: false,
                  enabled: widget.store.membersOf(group).isNotEmpty,
                  onStart: _startTalking,
                  onStop: _stopTalking,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
