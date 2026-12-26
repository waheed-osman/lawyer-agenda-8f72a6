import 'package:flutter/material.dart';

bool get isMobilePlatform => false;
bool get isDesktopPlatform => false;

Widget platformImageFile(
  String path, {
  double? width,
  double? height,
  BoxFit? fit,
  int? cacheWidth,
  int? cacheHeight,
  Widget Function(BuildContext, Object, StackTrace?)? errorBuilder,
}) =>
    Container(
      width: width,
      height: height,
      color: Colors.black12,
      alignment: Alignment.center,
      child: const Icon(Icons.image_outlined, color: Colors.black45),
    );
