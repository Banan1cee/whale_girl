// ignore_for_file: deprecated_member_use, use_key_in_widget_constructors
// ignore_for_file: prefer_const_constructors_in_immutables, prefer_interpolation_to_compose_strings
import 'package:flutter/material.dart';

class ThemePage extends StatelessWidget {
  ThemePage(this.page);

  final String page;

  @override
  Widget build(BuildContext context) {
    return Center(child: Text('Dart theme: ' + page));
  }
}
