/// Tracks which mesh conversation (if any) is currently on screen, so the
/// notification bridge can skip notifying about messages the user is
/// already looking at — mirrors `PusherService.activeChatId` for regular
/// chats.
class MeshActiveConversation {
  static int? currentNodeNum;
}
