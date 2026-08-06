import 'package:flutter/material.dart';

class TacticalHomeScreen extends StatelessWidget {
  const TacticalHomeScreen({super.key, this.onNavigateToTab, this.onOpenCallsDialer});
  final ValueChanged<int>? onNavigateToTab;
  final VoidCallback? onOpenCallsDialer;
  @override
  Widget build(BuildContext context) => const _PlaceholderPage(title: 'Secure apps');
}

class MessagingScreen extends StatelessWidget {
  const MessagingScreen({super.key});
  @override
  Widget build(BuildContext context) => const _PlaceholderPage(title: 'Messaging');
}

class RecentCallsScreen extends StatelessWidget {
  const RecentCallsScreen({super.key});
  @override
  Widget build(BuildContext context) => const _PlaceholderPage(title: 'Recent calls');
}

class Profile extends StatelessWidget {
  const Profile({super.key});
  @override
  Widget build(BuildContext context) => const _PlaceholderPage(title: 'Profile');
}

class Settings extends StatelessWidget {
  const Settings({super.key});
  @override
  Widget build(BuildContext context) => const _PlaceholderPage(title: 'Settings');
}

class _PlaceholderPage extends StatelessWidget {
  const _PlaceholderPage({required this.title});
  final String title;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: Center(child: Text('$title is not part of this standalone app.')),
      );
}
