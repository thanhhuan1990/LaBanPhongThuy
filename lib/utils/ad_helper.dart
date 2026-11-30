import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import 'logger.dart';

class AdHelper {
  // Google's sample ad unit IDs, used in debug builds to avoid invalid traffic on real units.
  static const String _testBannerAdUnitId = 'ca-app-pub-3940256099942544/9214589741';
  static const String _testInterstitialAdUnitId = 'ca-app-pub-3940256099942544/1033173712';
  static const String _testBannerAdUnitIdIOS = 'ca-app-pub-3940256099942544/2435281174';
  static const String _testInterstitialAdUnitIdIOS = 'ca-app-pub-3940256099942544/4411468910';

  // TODO(iOS): dán ad unit iOS từ AdMob (app iOS ~2997503199). Khi còn rỗng, bản iOS release không tải quảng cáo.
  static const String _bannerHomeIOS = 'ca-app-pub-9710312053534636/5665909466';
  static const String _interstitialIOS = 'ca-app-pub-9710312053534636/6975121705';

  /// Requests the latest consent info (UMP) and shows the consent form if required.
  /// Completes when ads may be requested; failures are logged and do not block the app.
  static Future<void> gatherConsent() {
    final Completer<void> completer = Completer<void>();
    ConsentInformation.instance.requestConsentInfoUpdate(
      ConsentRequestParameters(),
      () async {
        if (await ConsentInformation.instance.isConsentFormAvailable()) {
          _loadConsentFormIfRequired(completer);
        } else {
          completer.complete();
        }
      },
      (FormError error) {
        logError('requestConsentInfoUpdate failed: ${error.message}');
        completer.complete();
      },
    );
    return completer.future;
  }

  static void _loadConsentFormIfRequired(Completer<void> completer) {
    ConsentForm.loadConsentForm(
      (ConsentForm form) async {
        if (await ConsentInformation.instance.getConsentStatus() == ConsentStatus.required) {
          form.show((FormError? error) {
            if (error != null) {
              logError('ConsentForm show failed: ${error.message}');
            }
            completer.complete();
          });
        } else {
          completer.complete();
        }
      },
      (FormError error) {
        logError('ConsentForm load failed: ${error.message}');
        completer.complete();
      },
    );
  }

  static String getBannerAdUnitId(String screen) {
    if (kDebugMode) {
      return Platform.isIOS ? _testBannerAdUnitIdIOS : _testBannerAdUnitId;
    }
    switch (screen) {
      case 'Home':
        return Platform.isIOS ? _bannerHomeIOS : 'ca-app-pub-9710312053534636/7759249793';
      default:
        return '';
    }
  }

  static String getInterstitialAdUnitId({String? screen}) {
    if (kDebugMode) {
      return Platform.isIOS ? _testInterstitialAdUnitIdIOS : _testInterstitialAdUnitId;
    }
    switch (screen) {
      default:
        return Platform.isIOS ? _interstitialIOS : 'ca-app-pub-9710312053534636/4414901158';
    }
  }

  // Interstitial frequency rules: only shown at a natural break (after a completed lookup),
  // never right after launch, and with a cooldown between two ads.
  static const Duration _interstitialFirstShowDelay = Duration(seconds: 5);
  static const Duration _interstitialCooldown = Duration(seconds: 60);
  static const int _lookupsPerInterstitial = 1;
  // A loaded interstitial is only valid for about one hour.
  static const Duration _interstitialExpiration = Duration(minutes: 55);
  static const int _maxInterstitialLoadRetries = 5;

  // Set when the first interstitial is preloaded at startup (static finals are lazy in Dart).
  static DateTime? _sessionStart;
  static InterstitialAd? _interstitialAd;
  static DateTime? _interstitialLoadedAt;
  static DateTime? _lastInterstitialShownAt;
  static bool _isLoadingInterstitial = false;
  static bool _isShowingInterstitial = false;
  static int _interstitialLoadRetries = 0;
  static int _lookupsSinceInterstitial = 0;

  /// Preloads an interstitial so it can be shown instantly at the next break point.
  static void createInterstitialAd({String? screen}) {
    _sessionStart ??= DateTime.now();
    if (_interstitialAd != null || _isLoadingInterstitial) {
      return;
    }
    if (getInterstitialAdUnitId(screen: screen).isEmpty) {
      return;
    }
    _isLoadingInterstitial = true;
    InterstitialAd.load(
      adUnitId: AdHelper.getInterstitialAdUnitId(screen: screen),
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (InterstitialAd ad) {
          logDebug('InterstitialAd loaded');
          _isLoadingInterstitial = false;
          _interstitialLoadRetries = 0;
          _interstitialAd = ad;
          _interstitialLoadedAt = DateTime.now();
        },
        onAdFailedToLoad: (LoadAdError error) {
          logDebug('InterstitialAd failed to load: $error');
          _isLoadingInterstitial = false;
          _retryInterstitialLoad(screen: screen);
        },
      ),
    );
  }

  /// Exponential backoff (2s, 4s, 8s...) so a no-fill does not hammer the ad server.
  static void _retryInterstitialLoad({String? screen}) {
    if (_interstitialLoadRetries >= _maxInterstitialLoadRetries) {
      _interstitialLoadRetries = 0;
      return;
    }
    _interstitialLoadRetries++;
    Timer(Duration(seconds: 1 << _interstitialLoadRetries), () => createInterstitialAd(screen: screen));
  }

  /// Called when the user finishes a lookup (changed gender/year, turned the phone and held it still).
  /// Shows the preloaded interstitial if all frequency rules pass.
  static void onLookupCompleted() {
    _lookupsSinceInterstitial++;
    if (_canShowInterstitial()) {
      _showInterstitialAd();
    } else if (_interstitialAd == null) {
      createInterstitialAd();
    }
  }

  /// true nếu đang hiện hoặc vừa hiện quảng cáo toàn màn hình (< 60 giây) – lúc này không mời đánh giá.
  static bool get recentlyShowedFullScreenAd {
    final DateTime? last = _lastInterstitialShownAt;
    return _isShowingInterstitial || (last != null && DateTime.now().difference(last) < const Duration(seconds: 60));
  }

  static bool _canShowInterstitial() {
    final String? skipReason = _interstitialSkipReason();
    if (skipReason != null) {
      logDebug('InterstitialAd skipped: $skipReason');
    }
    return skipReason == null;
  }

  static String? _interstitialSkipReason() {
    final DateTime now = DateTime.now();
    if (_isShowingInterstitial) {
      return 'already showing';
    }
    if (_interstitialAd == null) {
      return 'not loaded yet';
    }
    if (now.difference(_interstitialLoadedAt!) > _interstitialExpiration) {
      _interstitialAd!.dispose();
      _interstitialAd = null;
      return 'expired';
    }
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return 'app not in foreground';
    }
    if (_lookupsSinceInterstitial < _lookupsPerInterstitial) {
      return 'lookups $_lookupsSinceInterstitial/$_lookupsPerInterstitial';
    }
    final Duration sinceStart = now.difference(_sessionStart ?? now);
    if (sinceStart < _interstitialFirstShowDelay) {
      return 'first ad allowed after ${_interstitialFirstShowDelay.inSeconds}s, now ${sinceStart.inSeconds}s';
    }
    final DateTime? lastShownAt = _lastInterstitialShownAt;
    if (lastShownAt != null && now.difference(lastShownAt) < _interstitialCooldown) {
      return 'cooldown, ${now.difference(lastShownAt).inSeconds}s since last ad';
    }
    return null;
  }

  static void _showInterstitialAd() {
    final InterstitialAd ad = _interstitialAd!;
    _interstitialAd = null;
    _isShowingInterstitial = true;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdShowedFullScreenContent: (InterstitialAd ad) {
        logDebug('InterstitialAd shown');
        _lastInterstitialShownAt = DateTime.now();
        _lookupsSinceInterstitial = 0;
      },
      onAdDismissedFullScreenContent: (InterstitialAd ad) {
        _isShowingInterstitial = false;
        ad.dispose();
        createInterstitialAd();
      },
      onAdFailedToShowFullScreenContent: (InterstitialAd ad, AdError error) {
        logError('onAdFailedToShowFullScreenContent: ${error.message}');
        _isShowingInterstitial = false;
        ad.dispose();
        createInterstitialAd();
      },
    );
    ad.show();
  }
}
