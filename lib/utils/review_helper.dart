import 'package:in_app_review/in_app_review.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ad_helper.dart';
import 'logger.dart';

/// Hộp đánh giá trong app (Google Play In-App Review).
/// - Chỉ gọi sau khi người dùng xem xong một hướng (tra cứu hoàn tất), từ lần thứ [_minMoments].
/// - Người dùng đã mở app ≥ [_minDays] ngày khác nhau; hỏi lại sau ít nhất 60 ngày.
/// - Không hiện khi đang/vừa hiện quảng cáo toàn màn hình (60 giây).
/// - KHÔNG hỏi trước "bạn có thích app không" để lọc người dùng, không thưởng để đổi đánh giá (Google cấm).
/// Google tự giới hạn số lần hiện (quota), nên gọi không có nghĩa là hộp chắc chắn hiện.
class ReviewHelper {
  static const String _kDays = 'iar_active_days';
  static const String _kLastDay = 'iar_last_day';
  static const String _kLastAt = 'iar_last_at';
  static const String _kMoments = 'iar_moments';
  static const int _minDays = 2;
  static const int _minMoments = 3;
  static const Duration _gap = Duration(days: 60);

  static int _today() {
    final DateTime n = DateTime.now();
    return DateTime.utc(n.year, n.month, n.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
  }

  /// Gọi mỗi lần app khởi động: đếm số ngày khác nhau có dùng app.
  static Future<void> recordActiveDay() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      final int d = _today();
      if (p.getInt(_kLastDay) != d) {
        await p.setInt(_kLastDay, d);
        await p.setInt(_kDays, (p.getInt(_kDays) ?? 0) + 1);
      }
    } catch (e) {
      logError('ReviewHelper.recordActiveDay: $e');
    }
  }

  /// Gọi khi người dùng vừa xem xong một hướng.
  static Future<void> onHappyMoment() async {
    try {
      final SharedPreferences p = await SharedPreferences.getInstance();
      final int moments = (p.getInt(_kMoments) ?? 0) + 1;
      await p.setInt(_kMoments, moments);
      if (moments < _minMoments) return;
      if ((p.getInt(_kDays) ?? 0) < _minDays) return;
      final int now = DateTime.now().millisecondsSinceEpoch;
      if (now - (p.getInt(_kLastAt) ?? 0) < _gap.inMilliseconds) return;
      if (AdHelper.recentlyShowedFullScreenAd) return;
      final InAppReview review = InAppReview.instance;
      if (!await review.isAvailable()) return;
      await p.setInt(_kLastAt, now);
      logDebug('InAppReview requested');
      await review.requestReview();
    } catch (e) {
      logError('ReviewHelper.onHappyMoment: $e');
    }
  }
}
