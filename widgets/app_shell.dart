import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../widgets/styles.dart';
import 'app_sidebar.dart';

/// Shares only navigation state. Existing pages retain their own AppBars,
/// Scaffolds, data loading, editing and PDF export logic.
class AppShellController extends ChangeNotifier {
  // AuthGate and nested route observers can call the controller during layout.
  // Change data immediately, but notify the shell only when rendering is safe.
  bool _notificationScheduled = false;
  bool _disposed = false;

  void _notifySafely() {
    if (_disposed || _notificationScheduled) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _notificationScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _notificationScheduled = false;
        if (!_disposed) notifyListeners();
      });
    } else {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  bool _authorized = false;
  String? _role;
  String _currentSection = 'dashboard';
  String? _selectedSiteId;
  String? _selectedSiteName;
  String? _selectedReportSection;
  DateTime _selectedPeriod = DateTime(DateTime.now().year, DateTime.now().month);

  bool get authorized => _authorized;
  bool get isAdmin => _role == 'admin';
  String get currentSection => _currentSection;
  String? get selectedSiteId => _selectedSiteId;
  String? get selectedSiteName => _selectedSiteName;
  String? get selectedReportSection => _selectedReportSection;
  DateTime get selectedPeriod => _selectedPeriod;

  void activate(String role) {
    if (_authorized && _role == role) return;
    _authorized = true;
    _role = role;
    _currentSection = 'dashboard';
    _notifySafely();
  }

  void deactivate() {
    if (!_authorized &&
        _role == null &&
        _selectedSiteId == null &&
        _selectedReportSection == null) {
      return;
    }
    _authorized = false;
    _role = null;
    _currentSection = 'dashboard';
    _selectedSiteId = null;
    _selectedSiteName = null;
    _selectedReportSection = null;
    _notifySafely();
  }

  void selectSection(String section) {
    if (_currentSection == section) return;
    _currentSection = section;
    _notifySafely();
  }

  /// Saves the dropdown selection without changing the current page.
  void rememberSite({required String id, required String name}) {
    if (_selectedSiteId == id && _selectedSiteName == name) return;
    _selectedSiteId = id;
    _selectedSiteName = name;
    _notifySafely();
  }

  void selectSite({required String id, required String name}) {
    _selectedSiteId = id;
    _selectedSiteName = name;
    _currentSection = 'reports';
    _notifySafely();
  }

  void selectReportSection(String? section) {
    if (_selectedReportSection == section) return;
    _selectedReportSection = section;
    _notifySafely();
  }

  void selectPeriod(DateTime date) {
    final value = DateTime(date.year, date.month, 1);
    if (_selectedPeriod.year == value.year &&
        _selectedPeriod.month == value.month) {
      return;
    }
    _selectedPeriod = value;
    _notifySafely();
  }
}

/// Tracks high-level navigation so the sidebar selection follows Back buttons.
/// Unknown routes are the existing reporting subpages and retain their parent
/// section (usually Monthly Reports).
class AppShellRouteObserver extends NavigatorObserver {
  AppShellRouteObserver(this.controller);

  final AppShellController controller;
  Route<dynamic>? _activeRoute;
  String? get activeRouteName => _activeRoute?.settings.name;

  /// Push an actual page into the app's inner Navigator. Menu selection is
  /// presentation state only. A cached route name alone is not sufficient:
  /// the route must still be current in this Navigator to skip a duplicate.
  Future<T?>? openPage<T extends Object?>(
    NavigatorState navigator, {
    required String name,
    required WidgetBuilder builder,
  }) {
    final route = _activeRoute;
    if (route != null &&
        identical(route.navigator, navigator) &&
        route.isCurrent &&
        route.settings.name == name) {
      return null;
    }
    return navigator.push<T>(MaterialPageRoute<T>(
      settings: RouteSettings(name: name),
      builder: builder,
    ));
  }

  void _syncRoute(Route<dynamic>? route) {
    _activeRoute = route;
    if (route == null) return;
    if (route.isFirst) {
      controller.selectSection('dashboard');
      return;
    }
    switch (route.settings.name) {
      case 'app:properties':
        controller.selectSection('properties');
        break;
      case 'app:staff':
        controller.selectSection('staff');
        break;
      case 'app:smart-import':
        controller.selectSection('smart-import');
        break;
      case 'app:reports':
      case 'app:report-details':
        controller.selectSection('reports');
        break;
    }
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _syncRoute(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _syncRoute(previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (identical(_activeRoute, route)) _syncRoute(previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (identical(_activeRoute, oldRoute) || newRoute?.isCurrent == true) {
      _syncRoute(newRoute);
    }
  }
}

/// Places a fixed side menu alongside the application's Navigator.
/// A thin black area at the top of the sidebar extends the existing AppBar
/// background, so every page keeps exactly its current AppBar (no duplication).
///
/// Because the Navigator is a single child, routes pushed by existing modules
/// also keep the sidebar without changing those modules.
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.child,
    required this.controller,
    required this.onNavigate,
    required this.onOpenPeriod,
  });

  final Widget child;
  final AppShellController controller;
  final ValueChanged<String> onNavigate;
  final ValueChanged<DateTime> onOpenPeriod;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  bool _expanded = true;
  bool _mobileMenuOpen = false;

  void _handleNavigation(String destination) {
    if (_mobileMenuOpen) {
      setState(() => _mobileMenuOpen = false);
    }
    // The destination handler owns navigation and selection. Preselecting here
    // caused the Smart Import route guard to suppress the first tap.
    widget.onNavigate(destination);
  }

  void _openPeriod(DateTime selected) {
    if (_mobileMenuOpen) {
      setState(() => _mobileMenuOpen = false);
    }
    widget.onOpenPeriod(selected);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      child: widget.child,
      builder: (context, navigatorChild) {
        // Keep the Navigator in the same widget subtree before and after
        // sign-in, so authentication does not reset its route stack.
        // AppShell is the full-window MaterialApp home. MediaQuery avoids
        // constructing a nested Navigator inside a layout-time builder.
        final width = MediaQuery.sizeOf(context).width;
        final authenticated = widget.controller.authorized;
        final desktop = authenticated && width >= 900;
        final sidebarWidth = desktop ? (_expanded ? 236.0 : 64.0) : 0.0;

        return Stack(
          children: <Widget>[
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.only(left: sidebarWidth),
                child: navigatorChild!,
              ),
            ),
            if (desktop)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: sidebarWidth,
                child: Column(
                  children: <Widget>[
                    _topBarExtension(
                      expanded: _expanded,
                      onPressed: () => setState(
                        () => _expanded = !_expanded,
                      ),
                    ),
                    Expanded(
                      child: AppSidebar(
                        controller: widget.controller,
                        expanded: _expanded,
                        onExpand: () => setState(() => _expanded = true),
                        onNavigate: _handleNavigation,
                        onOpenPeriod: _openPeriod,
                      ),
                    ),
                  ],
                ),
              ),
            if (authenticated && !desktop) ...<Widget>[
              if (_mobileMenuOpen)
                Positioned.fill(
                  child: Material(
                    color: Colors.black45,
                    child: InkWell(
                      onTap: () => setState(() => _mobileMenuOpen = false),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              if (_mobileMenuOpen)
                Positioned(
                  left: 0,
                  top: kToolbarHeight + 3,
                  bottom: 0,
                  width: width < 310
                      ? width * 0.88
                      : 284,
                  child: Material(
                    elevation: 14,
                    child: AppSidebar(
                      controller: widget.controller,
                      expanded: true,
                      onExpand: () {},
                      onNavigate: _handleNavigation,
                      onOpenPeriod: _openPeriod,
                    ),
                  ),
                ),
              Positioned(
                left: 12,
                top: kToolbarHeight + 12,
                child: Material(
                  color: AppColors.black,
                  elevation: 3,
                  borderRadius: BorderRadius.circular(9),
                  child: IconButton(
                    icon: Icon(
                      _mobileMenuOpen ? Icons.close : Icons.menu,
                      color: Colors.white,
                    ),
                    tooltip: _mobileMenuOpen ? 'Close menu' : 'Open menu',
                    onPressed: () => setState(
                      () => _mobileMenuOpen = !_mobileMenuOpen,
                    ),
                  ),
                ),
              ),
            ],
            // Draw one continuous 3 px red line over both the sidebar
            // header extension and each page's existing AppBar divider.
            if (desktop)
              Positioned(
                left: 0,
                right: 0,
                top: kToolbarHeight,
                height: 3,
                child: const IgnorePointer(
                  child: ColoredBox(color: AppColors.red),
                ),
              ),
          ],
        );
      },
    );
  }

  /// The actual page AppBar remains in the existing Scaffold on the right.
  /// Only the menu button occupies the left header area, so the brand name
  /// is not rendered twice and the black/red header runs edge to edge.
  Widget _topBarExtension({
    required bool expanded,
    required VoidCallback onPressed,
  }) {
    return Container(
      height: kToolbarHeight + 3,
      decoration: const BoxDecoration(
        color: AppColors.black,
        border: Border(
          bottom: BorderSide(color: AppColors.red, width: 3),
        ),
      ),
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.only(left: 8),
      child: IconButton(
        onPressed: onPressed,
        icon: Icon(
          expanded ? Icons.menu_open_rounded : Icons.menu_rounded,
          color: Colors.white,
        ),
        tooltip: expanded ? 'Collapse sidebar' : 'Expand sidebar',
      ),
    );
  }
}
