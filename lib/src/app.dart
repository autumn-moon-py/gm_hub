import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get/get.dart';

import 'router/app_pages.dart';
import 'router/app_routes.dart';

class GmHubApp extends StatelessWidget {
  final String? initialProjectFilePath;
  final GlobalKey<NavigatorState> navigatorKey;

  const GmHubApp({
    super.key,
    this.initialProjectFilePath,
    required this.navigatorKey,
  });

  @override
  Widget build(BuildContext context) {
    return GetMaterialApp(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('en'),
        Locale('zh', 'CN'),
        Locale('zh', 'TW'),
      ],
      navigatorKey: navigatorKey,
      navigatorObservers: [_TooltipDismissObserver()],
      title: '主持中枢',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF006B5E)),
        // Tooltip 的 OverlayPortal 语义节点在弹窗/菜单遮挡时容易变成孤儿节点，
        // 导致 Windows 无障碍桥刷 AXTree 错误。立即移除可避免残留。
        tooltipTheme: const TooltipThemeData(exitDuration: Duration.zero),
      ),
      initialRoute: AppRoutes.main,
      getPages: AppPages.routes(initialProjectFilePath: initialProjectFilePath),
    );
  }
}

/// 任何新路由（弹窗、菜单）推入前收起 Tooltip，避免其 OverlayPortal 语义节点
/// 被 BlockSemantics 遮住后变成孤儿节点，导致 Windows AXTree 更新报错。
class _TooltipDismissObserver extends NavigatorObserver {
  _TooltipDismissObserver();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    Tooltip.dismissAllToolTips();
    super.didPush(route, previousRoute);
  }
}
