# 📁 Wacky Water App — `lib` Directory Structure & File Index

Below is the complete, organized list of all directories and `.dart` source files inside the `lib/` folder of the Wacky Water Flutter project:

---

## 📂 Root Application Entry Point
```
lib/
└── main.dart                             # Flutter app entry point, Supabase initialization, and AuthGate
```

---

## 📂 `lib/constants/`
*Contains app-wide constant configurations, pricing models, and geographical service area bounds.*
```
lib/constants/
├── auth_config.dart                      # Auth configuration constants
├── pricing.dart                          # Water pricing, Haversine distance, meter tiers (₱5, ₱10, ₱15), & 50km GPS coverage validation
└── service_areas.dart                    # List of covered barangays and municipal areas (Tungawan, R.T. Lim, Ipil)
```

---

## 📂 `lib/screens/`
*Role-based UI screens divided into authentication, customer, driver, and admin modules.*

### 📄 Root Router
```
lib/screens/
└── role_router.dart                      # Looks up user role in Supabase profiles and routes to Customer, Driver, or Admin screen tree
```

### 🔐 `lib/screens/auth/`
```
lib/screens/auth/
├── login_screen.dart                     # Customer, Driver & Admin login with email/password and Forgot Password shortcut
├── register_screen.dart                  # Streamlined 2-step registration (Account Info -> 6-Digit Email OTP -> Done) with mandatory contact phone
└── forgot_password_screen.dart           # 3-step 6-digit email OTP password reset wizard calling reset-password Edge Function
```

### 🚰 `lib/screens/customer/`
```
lib/screens/customer/
├── customer_home_screen.dart             # Aquatic dashboard with next refill estimate badge, action cards, and bottom navigation
├── customer_profile_screen.dart          # Customer profile overview, household info, saved locations, and Settings shortcut
├── household_info_screen.dart            # Household profile details and water usage preferences
├── ml_training_screen.dart               # Station ML model training and dataset status view
├── order_history_screen.dart             # Order history list with cancellation reason dialog and real-time status pills
├── order_success_screen.dart             # Order confirmation receipt and delivery tracking shortcut
├── order_water_screen.dart               # Order water flow with pinned address, meter distance delivery fee, and order confirmation modal
├── prediction_result_screen.dart         # Station ML demand prediction result details
├── saved_locations_screen.dart           # Interactive Leaflet map with GPS location pinning and saved address management
└── settings_screen.dart                  # Settings menu with Account editing, Push Notifications, Dynamic Languages (English, Tagalog, Bisaya), Font Size, and Legal Info
```

### 🚚 `lib/screens/driver/`
```
lib/screens/driver/
├── delivery_completed_screen.dart        # Complete delivery confirmation screen with transaction summary
├── delivery_details_screen.dart          # Essential order view (Gallons, Water, Ordered On, Location, Total Amount to Pay, and Cancel Delivery button)
├── driver_assign_orders_screen.dart      # Driver order assignment management
├── driver_enroute_screen.dart            # Driver en-route navigation view with OSRM turn-by-turn routing
├── driver_history_tab.dart               # Delivery history grouped hierarchically by Month and Day with Expand/Collapse buttons
├── driver_home_screen.dart               # Driver portal home with persistent online switch and delivery stop list
├── driver_navigation_screen.dart         # Active route Leaflet navigation view
├── driver_profile_tab.dart               # Driver profile header, assigned vehicle, contact phone management, and logout
├── driver_route_screen.dart              # Interactive route map with stop markers and customer location cards
├── driver_transaction_records_tab.dart   # "Submit Record" button, Edit & Delete sales actions, and cash collection summary
├── emergency_report_sheet.dart           # High-contrast emergency report selection sheet
└── transaction_record_screen.dart        # "Add Transaction Record" form (Walk-in only, Location picker, Camera proof photo)
```

### 🛡️ `lib/screens/admin/`
```
lib/screens/admin/
├── admin_announcements_screen.dart      # Station broadcast announcements manager
├── admin_dashboard_tab.dart             # System KPIs, FL Chart demand forecast (minY: 0, 14-day X-axis spacing), and delivery fee rate editor
├── admin_drawer.dart                    # Admin side navigation drawer
├── admin_driver_map_screen.dart          # Live driver GPS location tracking map
├── admin_drivers_screen.dart            # Driver fleet management (L300, Bungo, Bitcho vehicle assignment)
├── admin_emergency_reports_screen.dart   # Real-time driver emergency alerts monitor
├── admin_home_screen.dart               # Admin navigation shell
├── daily_transactions_screen.dart       # Sales records grouped by Month and Day; Today's Driver Records grouped by driver name with expand/collapse toggles
├── delivery_requests_screen.dart        # Pending delivery requests grouped by barangay with bulk driver assignment
├── delivery_schedule_screen.dart        # 3-tier barangay priority schedule queue
└── forecast_screen.dart                 # Machine Learning LightGBM demand forecast visualization
```

---

## 📂 `lib/services/`
*Backend communication, Supabase database queries, location services, and language localization.*
```
lib/services/
├── delivery_fee_service.dart             # Dynamic delivery fee rates fetched from app_settings
├── driver_delivery_service.dart          # Complete delivery logic with customer_transactions RLS fallback handling
├── driver_location_service.dart          # Persistent background/foreground driver GPS tracking
├── forecast_service.dart                 # LightGBM daily water demand forecast engine
├── kyc_service.dart                      # 6-digit email OTP generation and verification
├── language_service.dart                 # ValueNotifier translations for English, Tagalog, and Bisaya
├── order_estimate_service.dart           # Next refill date estimation algorithm based on household size and gallons
└── osrm_service.dart                     # OpenStreetMap OSRM routing and turn-by-turn navigation API
```

---

## 📂 `lib/theme/`
*Design system tokens, color palettes, and Material 3 theme configurations.*
```
lib/theme/
├── app_colors.dart                       # Central design system color tokens (Deep Ocean, Aqua Blue, Ink Dark, etc.)
├── app_theme.dart                        # Material 3 role-based themes (customerTheme, driverTheme, adminTheme)
└── water_theme.dart                      # Primary water theme definitions
```

---

## 📂 `lib/utils/`
*Helper utilities for date/time formatting and form validation.*
```
lib/utils/
├── format.dart                           # Date and time 12-hour AM/PM formatting helpers
└── validators.dart                       # Input form validators for letters, numbers, email, and password strength
```

---

## 📂 `lib/widgets/`
*Reusable UI components, liquid buttons, and animated water surfaces.*
```
lib/widgets/
├── announcement_banner.dart              # Station announcement alert banner
├── app_inputs.dart                       # Styled text input fields
├── brand_header.dart                     # Wacky Water gradient header
├── confirm_logout.dart                   # Standard logout confirmation dialog
├── logout_confirm.dart                   # Logout helper
├── reminder_notification_card.dart       # Next refill nudge notification card
├── stop_badge.dart                       # Numbered stop badge icon for driver routes
├── water_ripple_scaffold.dart            # Universal scaffold wrapper rendering assets/water-bg.jpg, animated waves, and touch ripples
└── watery_button.dart                    # Liquid gradient primary action button
```
