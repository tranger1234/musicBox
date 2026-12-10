import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core.dart';
import 'desktop_ui.dart';
import 'engine_android.dart';
import 'mobile_ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
    );
  }
  runApp(const MusicBoxApp());
}

class MusicBoxApp extends StatefulWidget {
  const MusicBoxApp({super.key});

  @override
  State<MusicBoxApp> createState() => _MusicBoxAppState();
}

class _MusicBoxAppState extends State<MusicBoxApp> {
  final AppController _controller = AppController();

  @override
  void initState() {
    super.initState();
    _controller.refreshModelState();
    if (Platform.isAndroid) {
      AndroidPlatform.onSharedFiles(_controller.addFiles);
      AndroidPlatform.initialSharedFiles().then((files) {
        if (files.isNotEmpty) _controller.addFiles(files);
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'musicBox',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF7C5CFF),
          brightness: Brightness.dark,
        ),
        fontFamilyFallback: const [
          'Microsoft YaHei',
          'PingFang SC',
          'sans-serif',
        ],
      ),
      home: Platform.isAndroid
          ? MobileHome(controller: _controller)
          : DesktopHome(controller: _controller),
    );
  }
}
