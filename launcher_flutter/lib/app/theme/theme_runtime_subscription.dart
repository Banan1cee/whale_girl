import 'dart:convert';
import 'package:flutter/foundation.dart';

/// The subscription belongs to the visible document, not the kernel process.
class ThemeRuntimeSubscription {
  ThemeRuntimeSubscription(
      {required this.source, required this.readStatus, required this.emit});

  final Listenable source;
  final Map<String, Object?> Function() readStatus;
  final void Function(Map<String, Object?>) emit;
  bool _listening = false;
  String? _last;

  void start() {
    if (_listening) return;
    _listening = true;
    _last = null;
    source.addListener(_changed);
    _changed();
  }

  void _changed() {
    if (!_listening) return;
    final response = readStatus();
    if (response['ok'] != true) {
      stop();
      return;
    }
    final result = response['result'];
    if (result is! Map<String, Object?>) return;
    final fingerprint = jsonEncode(result);
    if (fingerprint == _last) return;
    _last = fingerprint;
    emit(Map<String, Object?>.unmodifiable(result));
  }

  void stop() {
    if (!_listening) return;
    _listening = false;
    source.removeListener(_changed);
    _last = null;
  }
}
