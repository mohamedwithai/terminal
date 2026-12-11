import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/providers/session_tabs_providers.dart';
import 'package:ssh_app/screens/connections_screen.dart';
import 'package:ssh_app/screens/hosts_screen.dart';
import 'package:ssh_app/screens/settings_screen.dart';
import 'package:ssh_app/screens/terminal_workspace.dart';

/// The bottom navigation (Hosts, Connections, Settings) and, over it, the
/// terminal workspace while sessions are shown. The workspace stays mounted
/// when it is hidden, so the sessions keep running behind the host list.
/// Keys, snippets and files open from the shortcuts on the Hosts tab.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key, this.initialTab = 0});

  final int initialTab;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  late var _tab = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    final sessions = ref.watch(sessionTabsProvider);
    final showWorkspace = sessions.visible && sessions.tabs.isNotEmpty;
    return PopScope(
      // Back from the terminals goes to the host list; sessions stay open.
      canPop: !showWorkspace,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          ref.read(sessionTabsProvider.notifier).hide();
        }
      },
      child: Scaffold(
        body: IndexedStack(
          index: showWorkspace ? 3 : _tab,
          children: const [
            HostsScreen(),
            ConnectionsScreen(),
            SettingsScreen(),
            TerminalWorkspace(),
          ],
        ),
        bottomNavigationBar: showWorkspace
            ? null
            : NavigationBar(
                selectedIndex: _tab,
                onDestinationSelected: (index) => setState(() => _tab = index),
                destinations: [
                  const NavigationDestination(
                    icon: Icon(Icons.dns_outlined),
                    selectedIcon: Icon(Icons.dns),
                    label: 'Hosts',
                  ),
                  NavigationDestination(
                    icon: Badge(
                      isLabelVisible: sessions.count > 0,
                      label: Text('${sessions.count}'),
                      child: const Icon(Icons.lan_outlined),
                    ),
                    selectedIcon: Badge(
                      isLabelVisible: sessions.count > 0,
                      label: Text('${sessions.count}'),
                      child: const Icon(Icons.lan),
                    ),
                    label: 'Connections',
                  ),
                  const NavigationDestination(
                    icon: Icon(Icons.settings_outlined),
                    selectedIcon: Icon(Icons.settings),
                    label: 'Settings',
                  ),
                ],
              ),
      ),
    );
  }
}
