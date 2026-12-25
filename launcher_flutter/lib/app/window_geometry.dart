import 'dart:math' as math;
import 'dart:ui';

import '../ui/tokens/launcher_tokens.dart';

Size launcherWindowSize(Size visibleSize) {
  final width = math.min(
    1440.0,
    math.max(LauncherTokens.minWindowWidth, visibleSize.width - 96),
  );
  final height = math.min(
    920.0,
    math.max(LauncherTokens.minWindowHeight, visibleSize.height - 96),
  );
  return Size(width, height);
}
