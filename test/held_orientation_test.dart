import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fleet_driver_app/ui/screens/camera_screen.dart';

void main() {
  test('a telefon tartása a gyorsulásmérő szerint', () {
    expect(heldOrientation(0.3, 9.7), DeviceOrientation.portraitUp);
    expect(heldOrientation(-0.2, -9.6), DeviceOrientation.portraitDown);
    expect(heldOrientation(9.6, 0.8), DeviceOrientation.landscapeLeft);
    expect(heldOrientation(-9.7, 1.1), DeviceOrientation.landscapeRight);
    expect(heldOrientation(0.4, 0.6), isNull); // laposan az asztalon
  });
}
