import 'package:walkie_talkie/services/offline_transport.dart';

import 'mesh_group.dart';
import 'mesh_group_store.dart';

/// Adapts [MeshGroupStore] — the mesh feature's own push-to-talk group
/// backend (roster sync, native audio capture, live auto-play, all riding
/// the mesh radio) — to the walkie-talkie package's
/// [WalkieTalkieOfflineTransport] interface.
///
/// This is what lets the *actual* walkie-talkie screens (`ChannelsScreen`/
/// `VoiceRecordingScreen`) be reused as-is for offline mesh PTT, instead of
/// duplicating their UI: `MeshGroupStore` already does everything the
/// interface asks for, this class just presents it in the shape those
/// screens expect.
class MeshWalkieTalkieBridge extends WalkieTalkieOfflineTransport {
  MeshWalkieTalkieBridge(this._groupStore) {
    _groupStore.addListener(notifyListeners);
  }

  final MeshGroupStore _groupStore;

  @override
  void dispose() {
    _groupStore.removeListener(notifyListeners);
    super.dispose();
  }

  @override
  List<Map<String, dynamic>> getChannels() => _groupStore.groups
      .map((g) => {
            'channel_encrypt': g.id,
            'id': g.id,
            'name': g.name,
            'member_count': g.memberNodeNums.length,
          })
      .toList(growable: false);

  @override
  List<Map<String, dynamic>> getActiveUsers(String channelId) {
    final group = _findGroup(channelId);
    if (group == null) return const [];
    return _groupStore
        .membersOf(group)
        .map((n) => {'user_encrypt': n.nodeId, 'name': n.resolvedDisplayName})
        .toList(growable: false);
  }

  @override
  Future<void> joinChannel(String channelId) => _groupStore.setActiveGroup(channelId);

  @override
  String? speakerOn(String channelId) {
    if (_groupStore.activeGroupId != channelId) return null;
    return _groupStore.speakingName;
  }

  @override
  Future<bool> startTalking(String channelId) => _groupStore.startPushToTalk();

  @override
  Future<void> cancelTalking(String channelId) => _groupStore.cancelPushToTalk();

  @override
  Future<int> finishTalking(String channelId) async {
    final group = _findGroup(channelId);
    if (group == null) return 0;
    return _groupStore.finishPushToTalk(group);
  }

  MeshGroup? _findGroup(String id) {
    for (final g in _groupStore.groups) {
      if (g.id == id) return g;
    }
    return null;
  }
}
