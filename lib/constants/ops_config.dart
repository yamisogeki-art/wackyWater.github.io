/// Operating numbers shared by the dashboard, forecast and schedule screens.
/// They match the Python forecasting script (forecasting/wacky_forecast.py),
/// so the app and the model describe the same rules.
library;

/// Daily delivery target in gallons (Python: TARGET).
const double kDailyTargetGallons = 300;

/// Gallons one L300 trip can carry. Used only for the "Estimated trips" figure.
const double kTripCapacityGallons = 100;

/// Extra water to prepare on top of the forecast ("Recommended production").
const double kProductionBuffer = 0.05;

/// Schedule tiers (Python: STALE_DAYS, TIER1_MIN_ORDERS, FORECAST_DAYS).
const int kStaleDays = 3;
const int kTier1MinOrders = 3;
const int kForecastDays = 3;

/// A driver counts as online if their position was updated within this window.
const Duration kDriverOnlineWindow = Duration(minutes: 5);
