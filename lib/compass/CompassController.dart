import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:get/get.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:la_ban_phong_thuy/utils/CanChiUtils.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/palette.dart';
import '../utils/ad_helper.dart';
import '../utils/logger.dart';
import '../utils/review_helper.dart';

enum CompassSensorStatus { waiting, ready, error, unsupported }

/// Created by Huan.Huynh on 22/Apr/2021
///
/// Copyright © 2021 by Huan.Huynh All rights reserved.
class CompassController extends GetxController {
  final Rxn<BannerAd> anchoredBanner = Rxn<BannerAd>();

  var count = 0.obs;
  increment() => count++;

  static const String _kGender = 'profile_gender';
  static const String _kBirthYear = 'profile_birth_year';

  var gender = "Nam".obs;
  setGender(String gender) {
    this.gender.value = gender;
    _onProfileChanged();
    _saveProfile();
  }

  var year = DateTime.now().obs;
  setYear(DateTime year) {
    this.year.value = year;
    _onProfileChanged();
    _saveProfile();
  }

  /// Giới tính + năm sinh lần trước: mở app là áp dụng luôn.
  Future<void> _loadProfile() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      final String? g = p.getString(_kGender);
      final int? y = p.getInt(_kBirthYear);
      if (g == 'Nam' || g == 'Nữ') gender.value = g!;
      if (y != null && y > 1800 && y < 2300) year.value = DateTime(y, 1);
    } catch (e) {
      logWarning('Không đọc được hồ sơ đã lưu: $e');
    }
  }

  Future<void> _saveProfile() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      await p.setString(_kGender, gender.value);
      await p.setInt(_kBirthYear, year.value.year);
    } catch (e) {
      logWarning('Không lưu được hồ sơ: $e');
    }
  }

  // A lookup is completed when, after changing gender/year, the user turns the phone
  // and then holds it still (within _lookupStableDegrees) for _lookupStableDuration.
  static const double _lookupMinRotationDegrees = 15;
  static const double _lookupStableDegrees = 5;
  static const Duration _lookupStableDuration = Duration(seconds: 2);
  bool _awaitingLookup = false;
  bool _hasRotatedSinceProfileChange = false;
  double _profileChangedHeading = 0;
  double _stableAnchorHeading = 0;
  Timer? _lookupTimer;

  var hasPermissions = false.obs;

  /// Heading in degrees, normalized to [0, 360).
  Rx<double> heading = 0.0.obs;
  final Rx<CompassSensorStatus> sensorStatus = CompassSensorStatus.waiting.obs;
  StreamSubscription<CompassEvent>? _compassSubscription;

  @override
  void onInit() {
    super.onInit();
    _loadProfile();

    // The compass sensor does not need location permission, so start listening right away.
    _registerListener();
    Permission.locationWhenInUse.request().then((ignored) => _fetchPermissionStatus());

    _createAnchoredBanner();
  }

  @override
  void onClose() {
    _lookupTimer?.cancel();
    _compassSubscription?.cancel();
    anchoredBanner.value?.dispose();
    super.onClose();
  }

  void _onProfileChanged() {
    _lookupTimer?.cancel();
    _awaitingLookup = true;
    _hasRotatedSinceProfileChange = false;
    _profileChangedHeading = heading.value;
  }

  void _trackLookupRotation(double currentHeading) {
    if (!_awaitingLookup) {
      return;
    }
    if (!_hasRotatedSinceProfileChange) {
      if (_angleDistance(currentHeading, _profileChangedHeading) < _lookupMinRotationDegrees) {
        return;
      }
      _hasRotatedSinceProfileChange = true;
      _restartStableTimer(currentHeading);
      return;
    }
    // Still turning: restart the "hold still" countdown from the new direction.
    if (_angleDistance(currentHeading, _stableAnchorHeading) > _lookupStableDegrees) {
      _restartStableTimer(currentHeading);
    }
  }

  void _restartStableTimer(double anchorHeading) {
    _stableAnchorHeading = anchorHeading;
    _lookupTimer?.cancel();
    _lookupTimer = Timer(_lookupStableDuration, () {
      _awaitingLookup = false;
      AdHelper.onLookupCompleted();
      // Xem xong một hướng → có thể mời đánh giá (tự bỏ qua nếu vừa hiện quảng cáo).
      ReviewHelper.onHappyMoment();
    });
  }

  /// Smallest angle between two headings, in [0, 180].
  double _angleDistance(double a, double b) => ((a - b + 540) % 360 - 180).abs();

  void _fetchPermissionStatus() {
    Permission.locationWhenInUse.status.then((status) {
      hasPermissions.value = status == PermissionStatus.granted;
    });
  }

  void _registerListener() {
    final Stream<CompassEvent>? events = FlutterCompass.events;
    if (events == null) {
      sensorStatus.value = CompassSensorStatus.unsupported;
      return;
    }
    _compassSubscription?.cancel();
    _compassSubscription = events.listen(
      _onData,
      onError: (Object error) {
        logError('Compass sensor error: $error');
        sensorStatus.value = CompassSensorStatus.error;
      },
    );
  }

  void _onData(CompassEvent event) {
    final double? value = event.heading;
    // A null heading means the device has no compass sensor.
    if (value == null) {
      sensorStatus.value = CompassSensorStatus.unsupported;
      return;
    }
    // flutter_compass reports [-180, 180]; normalize so getDirection() gets [0, 360).
    heading.value = (value % 360 + 360) % 360;
    _trackLookupRotation(heading.value);
    sensorStatus.value = CompassSensorStatus.ready;
  }

  /// Màu chủ đạo theo ngũ hành mệnh của năm sinh.
  Color getAppColor() => ElementTheme.of(year.value).primary;

  int _bannerRetries = 0;

  Future<void> _createAnchoredBanner() async {
    if (anchoredBanner.value != null || AdHelper.getBannerAdUnitId('Home').isEmpty) {
      return;
    }
    final AnchoredAdaptiveBannerAdSize? size = await AdSize.getLargeAnchoredAdaptiveBannerAdSizeWithOrientation(
      Orientation.portrait,
      (Get.width > 0 ? Get.width : 360).truncate(),
    );

    if (size == null) {
      logWarning('Unable to get height of anchored banner.');
      return;
    }

    final BannerAd banner = BannerAd(
      size: size,
      request: const AdRequest(),
      adUnitId: AdHelper.getBannerAdUnitId('Home'),
      listener: BannerAdListener(
        onAdLoaded: (Ad ad) {
          logInfo('$BannerAd Loaded');
          anchoredBanner.value = ad as BannerAd;
        },
        onAdFailedToLoad: (Ad ad, LoadAdError error) {
          logError('$BannerAd failedToLoad: $error');
          ad.dispose();
          // Không có quảng cáo (no fill/mạng): thử lại sau, tối đa vài lần.
          if (_bannerRetries < 3) {
            _bannerRetries++;
            Future<void>.delayed(Duration(seconds: 30 * _bannerRetries), _createAnchoredBanner);
          }
        },
        onAdOpened: (Ad ad) => logDebug('$BannerAd onAdOpened.'),
        onAdClosed: (Ad ad) => logDebug('$BannerAd onAdClosed.'),
      ),
    );
    return banner.load();
  }
}
