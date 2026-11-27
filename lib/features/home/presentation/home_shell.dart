import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../../board/presentation/board_tab.dart';
import '../../chats/presentation/chats_tab.dart';
import '../../circle/domain/circle.dart';
import '../../lists/presentation/lists_tab.dart';

/// Main 3-tab Material 3 shell for an active Family Circle.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, required this.circle});

  final Circle circle;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _currentIndex = 0;

  Future<void> _copyInviteCode() async {
    await Clipboard.setData(ClipboardData(text: widget.circle.inviteCode));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Invite code ${widget.circle.inviteCode} copied'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const titles = ['Chats', 'Lists', 'Board'];

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.circle.name),
            Text(
              '${titles[_currentIndex]} • Code: ${widget.circle.inviteCode}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Copy Invite Code',
            icon: const Icon(Icons.copy_rounded),
            onPressed: _copyInviteCode,
          ),
          IconButton(
            tooltip: 'Sign Out',
            icon: const Icon(Icons.logout_rounded),
            onPressed: () => ref.read(authRepositoryProvider).signOut(),
          ),
        ],
      ),
      body: IndexedStack(
        index: _currentIndex,
        children: [
          ChatsTab(circle: widget.circle),
          ListsTab(circle: widget.circle),
          BoardTab(circle: widget.circle),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) => setState(() => _currentIndex = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.chat_bubble_outline_rounded),
            selectedIcon: Icon(Icons.chat_bubble_rounded),
            label: 'Chats',
          ),
          NavigationDestination(
            icon: Icon(Icons.checklist_rounded),
            selectedIcon: Icon(Icons.checklist_rtl_rounded),
            label: 'Lists',
          ),
          NavigationDestination(
            icon: Icon(Icons.push_pin_outlined),
            selectedIcon: Icon(Icons.push_pin_rounded),
            label: 'Board',
          ),
        ],
      ),
    );
  }
}
