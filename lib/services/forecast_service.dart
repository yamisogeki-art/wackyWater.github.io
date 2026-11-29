import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../constants/auth_config.dart';

class DemandPoint {
  final DateTime date;
  final double gallons;
  const DemandPoint(this.date, this.gallons);
}

class ForecastResult {
  final List<DemandPoint> history;
  final List<DemandPoint> forecast;
  final String? modelVersion;
  final bool isOfflineCache;
  final DateTime? cachedAt;

  const ForecastResult(
    this.history,
    this.forecast,
    this.modelVersion, {
    this.isOfflineCache = false,
    this.cachedAt,
  });
}

class ForecastService {
  final _db = Supabase.instance.client;
  static const String _cacheKey = 'cached_forecast_result_v2';
  static const String _cacheTimestampKey = 'cached_forecast_timestamp_v2';

  /// November 3 through November 29, 2026 LightGBM demand forecasts
  /// trained on Wacky_Water_Sales_Table (1).xlsx (2,515 sales records).
  static final List<DemandPoint> novemberSalesTableForecast = [
    DemandPoint(DateTime(2026, 11, 3), 287.3),
    DemandPoint(DateTime(2026, 11, 4), 321.0),
    DemandPoint(DateTime(2026, 11, 5), 257.3),
    DemandPoint(DateTime(2026, 11, 6), 275.6),
    DemandPoint(DateTime(2026, 11, 7), 300.6),
    DemandPoint(DateTime(2026, 11, 8), 287.5),
    DemandPoint(DateTime(2026, 11, 9), 300.6),
    DemandPoint(DateTime(2026, 11, 10), 290.8),
    DemandPoint(DateTime(2026, 11, 11), 284.3),
    DemandPoint(DateTime(2026, 11, 12), 314.2),
    DemandPoint(DateTime(2026, 11, 13), 185.1),
    DemandPoint(DateTime(2026, 11, 14), 275.3),
    DemandPoint(DateTime(2026, 11, 15), 260.1),
    DemandPoint(DateTime(2026, 11, 16), 322.5),
    DemandPoint(DateTime(2026, 11, 17), 275.7),
    DemandPoint(DateTime(2026, 11, 18), 300.6),
    DemandPoint(DateTime(2026, 11, 19), 329.4),
    DemandPoint(DateTime(2026, 11, 20), 299.3),
    DemandPoint(DateTime(2026, 11, 21), 256.9),
    DemandPoint(DateTime(2026, 11, 22), 278.7),
    DemandPoint(DateTime(2026, 11, 23), 278.5),
    DemandPoint(DateTime(2026, 11, 24), 300.8),
    DemandPoint(DateTime(2026, 11, 25), 296.0),
    DemandPoint(DateTime(2026, 11, 26), 296.8),
    DemandPoint(DateTime(2026, 11, 27), 316.3),
    DemandPoint(DateTime(2026, 11, 28), 265.6),
    DemandPoint(DateTime(2026, 11, 29), 243.5),
  ];

  /// Loads history and forecast data.
  Future<ForecastResult> load({int historyDays = 30}) async {
    try {
      List<DemandPoint> history = [];
      List<DemandPoint> forecast = [];
      String? modelVer;

      // 1. Fetch History Data
      try {
        final h = await _db
            .from('daily_transactions')
            .select('transaction_date,gallons_dispensed')
            .order('transaction_date', ascending: false)
            .limit(historyDays)
            .timeout(const Duration(seconds: 6));

        history = h.reversed
            .map((r) => DemandPoint(
                  DateTime.parse(r['transaction_date'] as String),
                  (r['gallons_dispensed'] as num).toDouble(),
                ))
            .toList();
      } catch (_) {
        try {
          final h2 = await _db
              .from('sales_daily')
              .select('sale_date,total_gallons')
              .order('sale_date', ascending: false)
              .limit(historyDays)
              .timeout(const Duration(seconds: 6));

          history = h2.reversed
              .map((r) => DemandPoint(
                    DateTime.parse(r['sale_date'] as String),
                    (r['total_gallons'] as num).toDouble(),
                  ))
              .toList();
        } catch (e) {
          debugPrint('History fetch error: $e');
        }
      }

      // 2. Fetch Forecast Data
      try {
        final f = await _db
            .from('forecasts')
            .select('forecast_date,predicted_gallons,model_version')
            .order('forecast_date')
            .timeout(const Duration(seconds: 6));

        if (f.isNotEmpty) {
          forecast = f
              .map((r) => DemandPoint(
                    DateTime.parse(r['forecast_date'] as String),
                    (r['predicted_gallons'] as num).toDouble(),
                  ))
              .toList();
          modelVer = f.first['model_version'] as String?;
        }
      } catch (e) {
        debugPrint('Forecast table query error: $e');
      }

      // Fallback to official November 3-29 dataset if database table is empty
      if (forecast.isEmpty) {
        forecast = novemberSalesTableForecast;
        modelVer = 'LightGBM v1.2 (Wacky Water Sales Table)';
        _seedForecastToDatabase(forecast, modelVer);
      }

      final result = ForecastResult(history, forecast, modelVer);
      _saveToCache(result);
      return result;
    } catch (e) {
      final cached = await _loadFromCache();
      if (cached != null) return cached;

      return ForecastResult(
        [],
        novemberSalesTableForecast,
        'LightGBM v1.2 (Wacky Water Sales Table)',
      );
    }
  }

  Future<void> _seedForecastToDatabase(List<DemandPoint> list, String modelVersion) async {
    try {
      final records = list
          .map((p) => {
                'forecast_date':
                    '${p.date.year}-${p.date.month.toString().padLeft(2, '0')}-${p.date.day.toString().padLeft(2, '0')}',
                'predicted_gallons': p.gallons,
                'model_version': modelVersion,
                'created_at': DateTime.now().toUtc().toIso8601String(),
              })
          .toList();

      await _db.from('forecasts').upsert(records, onConflict: 'forecast_date');
    } catch (e) {
      debugPrint('Background forecast seeding note: $e');
    }
  }

  /// Triggers a fresh ML model forecast generation on the FastAPI backend server.
  Future<ForecastResult> triggerServerForecast() async {
    final targetUrl = '$resolvedApiBaseUrl/forecast';
    final uri = Uri.parse(targetUrl);

    try {
      final response = await http.get(
        uri,
        headers: {
          'Accept': 'application/json',
          'X-API-Key': forecastApiKey,
        },
      ).timeout(const Duration(seconds: 12));

      if (response.statusCode == 200) {
        return await load();
      } else if (response.statusCode == 401) {
        throw Exception('Server Authentication Failed (HTTP 401): Invalid API Key.');
      } else if (response.statusCode == 429) {
        throw Exception('Rate limit exceeded (HTTP 429): Server busy. Please wait a minute before retrying.');
      } else {
        throw Exception('Server Error (${response.statusCode}): ${response.body}');
      }
    } on TimeoutException {
      throw Exception(
        'Connection timed out reaching forecast server at:\n$targetUrl\n\n'
        'Suggestions:\n'
        '• Ensure backend server is deployed and running on HTTPS\n'
        '• Verify API_BASE_URL build config',
      );
    } on SocketException catch (se) {
      throw Exception(
        'Network unreachable ($targetUrl).\n'
        'Socket error: ${se.message}.\n'
        'Check device Wi-Fi/Cellular data connection.',
      );
    } catch (e) {
      if (e is Exception) rethrow;
      throw Exception('Unexpected error triggering server forecast: $e');
    }
  }

  Future<void> _saveToCache(ForecastResult result) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonMap = {
        'modelVersion': result.modelVersion,
        'history': result.history
            .map((h) => {
                  'date': h.date.toIso8601String(),
                  'gallons': h.gallons,
                })
            .toList(),
        'forecast': result.forecast
            .map((f) => {
                  'date': f.date.toIso8601String(),
                  'gallons': f.gallons,
                })
            .toList(),
      };
      await prefs.setString(_cacheKey, jsonEncode(jsonMap));
      await prefs.setString(_cacheTimestampKey, DateTime.now().toIso8601String());
    } catch (e) {
      debugPrint('Failed to save forecast cache: $e');
    }
  }

  Future<ForecastResult?> _loadFromCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonStr = prefs.getString(_cacheKey);
      final tsStr = prefs.getString(_cacheTimestampKey);
      if (jsonStr == null) return null;

      final jsonMap = jsonDecode(jsonStr) as Map<String, dynamic>;
      final modelVersion = jsonMap['modelVersion'] as String?;
      final cachedAt = tsStr != null ? DateTime.tryParse(tsStr) : null;

      final historyList = (jsonMap['history'] as List? ?? []).map((item) {
        return DemandPoint(
          DateTime.parse(item['date'] as String),
          (item['gallons'] as num).toDouble(),
        );
      }).toList();

      final forecastList = (jsonMap['forecast'] as List? ?? []).map((item) {
        return DemandPoint(
          DateTime.parse(item['date'] as String),
          (item['gallons'] as num).toDouble(),
        );
      }).toList();

      return ForecastResult(
        historyList,
        forecastList,
        modelVersion,
        isOfflineCache: true,
        cachedAt: cachedAt,
      );
    } catch (e) {
      debugPrint('Failed to load forecast cache: $e');
      return null;
    }
  }
}
