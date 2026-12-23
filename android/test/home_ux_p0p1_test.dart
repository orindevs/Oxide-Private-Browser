import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
void main(){
 test('home ux settings defaults and tor level',(){
  const s=SettingsState();
  expect(s.showSpeedDialOnHome,isTrue); expect(s.showJumpBackIn,isTrue);
  expect(s.torSecurityLevel,TorSecurityLevel.safer);
  expect(s.copyWith(torSecurityLevel:TorSecurityLevel.safest).torSecurityLevel,TorSecurityLevel.safest);
 });
 test('home ux surfaces present',(){
  final h=File('lib/screens/home_screen.dart').readAsStringSync();
  for(final x in ['Customize Home','Paste and go','JUMP BACK IN','Sites and your network can still see your IP','Open Tor tab','Security level','New Identity','private_speed_dials_v1','_modeChips']) expect(h,contains(x),reason:x);
  expect(h,isNot(contains('_buildPrivateProtectionsCard')));
 });
}
