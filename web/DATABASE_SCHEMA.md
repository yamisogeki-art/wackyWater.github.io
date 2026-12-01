# Wacky Water Database Schema Documentation

This document describes the complete Supabase PostgreSQL database tables, columns, relationships, and data flows for **Assigned Orders in Driver App**, **Driver Add Record**, **Admin Sales Records**, **Demand Forecasting Pipeline**, and **Email Verification / Forgot Password OTPs**.

---

## 1. `delivery_requests` Table
> **Module**: Assigned Orders in Driver App & Admin Delivery Requests / Scheduling  
> **Purpose**: Manages customer refill requests from initial order placement, driver assignment, active transit, to completed delivery or cancellation.

| Column Name | Data Type | Key / Constraint | Description |
| :--- | :--- | :--- | :--- |
| **`id`** | `bigint` / `uuid` | **Primary Key** | Unique order request identifier. |
| **`customer_id`** | `uuid` | Foreign Key (`profiles.id`) | ID of the customer who placed the order. |
| **`address_id`** | `bigint` / `uuid` | Foreign Key (`customer_addresses.id`) | ID of the selected delivery location (contains GPS lat/lng and barangay). |
| **`driver_id`** | `uuid` | Foreign Key (`profiles.id`) | ID of the driver assigned to deliver this order. |
| **`gallons_requested`** | `numeric` | `NOT NULL` | Number of 5-gallon containers requested (e.g. `3`). |
| **`water_type`** | `text` | Default `'purified'` | Water product type (`'purified'` or `'mineral'`). |
| **`order_type`** | `text` | Default `'refill'` | Container type (`'refill'` or `'exchange'`). |
| **`status`** | `text` | `NOT NULL` | Order lifecycle status (`'pending'`, `'assigned'`, `'in_transit'`, `'delivered'`, `'cancelled'`). |
| **`notes`** | `text` | Optional | Driver delivery notes or customer cancellation reasons. |
| **`proof_photo_path`** | `text` | Optional | Storage bucket file path for Photo Proof of Delivery. |
| **`requested_at`** | `timestamptz` | Default `now()` | Timestamp when the order was submitted. |
| **`delivered_at`** | `timestamptz` | Optional | Timestamp when the driver completed delivery. |

---

## 2. `customer_transactions` Table
> **Module**: Driver Add Record / Sales Records & Admin All Records Organized Table  
> **Purpose**: **Single Unified Database Table** storing both assigned completed deliveries and walk-in/manual driver sales records. Serves as the primary source of truth for sales history and machine learning forecasting.

| Column Name | Data Type | Key / Constraint | Description |
| :--- | :--- | :--- | :--- |
| **`id`** | `uuid` | **Primary Key** | Unique transaction record identifier. |
| **`customer_id`** | `uuid` | Foreign Key (`profiles.id`) | ID of the customer (NULL for walk-in customers). |
| **`customer_name`** | `text` | Optional | Name of the customer (used for walk-in transactions). |
| **`driver_id`** | `uuid` | Foreign Key (`profiles.id`) | ID of the driver who completed or submitted the sale. |
| **`delivery_request_id`**| `bigint` / `uuid` | Foreign Key (`delivery_requests.id`) | Linked order request ID (NULL for walk-in sales). |
| **`transaction_date`** | `date` | `NOT NULL` | Calendar date of the sale (`YYYY-MM-DD`). |
| **`gallons`** | `numeric` | `NOT NULL` | Quantity of gallons sold/dispensed. |
| **`price_per_gallon`** | `numeric` | `NOT NULL` | Price per gallon rate in PHP (e.g. `₱20.00`). |
| **`delivery_fee_per_gallon`**| `numeric` | Default `0.0` | Distance-based delivery fee rate (₱5, ₱10, or ₱15). |
| **`total_amount`** | `numeric` | `NOT NULL` | Total sales amount in PHP (`gallons * (price + fee)`). |
| **`amount_paid`** | `numeric` | `NOT NULL` | Cash collected on delivery (`cod`). |
| **`water_type`** | `text` | Default `'purified'` | Water product type (`'purified'` or `'mineral'`). |
| **`order_type`** | `text` | Default `'refill'` | Container type (`'refill'` or `'exchange'`). |
| **`source_type`** | `text` | Default `'assigned_delivery'` | Sales origin classifier (`'assigned_delivery'` vs `'walk_in'`). |
| **`location`** | `text` | Optional | Barangay / delivery location name. |
| **`status`** | `text` | Default `'paid'` | Payment status (`'paid'` or `'unpaid'`). |
| **`payment_method`** | `text` | Default `'cod'` | Payment method code (`'cod'` = Cash on Delivery). |
| **`proof_photo_path`** | `text` | Optional | File path for Proof of Delivery photo. |
| **`created_at`** | `timestamptz` | Default `now()` | Exact timestamp when record was created. |

---

## 3. `daily_transactions` Table
> **Module**: Machine Learning Demand Forecasting Pipeline (Input Table)  
> **Purpose**: Stores daily aggregated gallon sums computed from `customer_transactions`. Used directly by LightGBM to construct time-series features (lags, rolling averages).

| Column Name | Data Type | Key / Constraint | Description |
| :--- | :--- | :--- | :--- |
| **`transaction_date`** | `date` | **Primary Key** | Calendar date (`YYYY-MM-DD`). |
| **`gallons_dispensed`**| `numeric` | `NOT NULL` | Sum of all gallons sold across assigned deliveries and walk-in records on that day. |
| **`updated_at`** | `timestamptz` | Default `now()` | Timestamp of last volume recalculation. |

---

## 4. `forecasts` Table
> **Module**: Machine Learning Demand Forecasting (Output Table)  
> **Purpose**: Stores predicted daily gallon demand values generated by the LightGBM model.

| Column Name | Data Type | Key / Constraint | Description |
| :--- | :--- | :--- | :--- |
| **`forecast_date`** | `date` | **Primary Key** | Target forecast calendar date (`YYYY-MM-DD`). |
| **`predicted_gallons`**| `numeric` | `NOT NULL` | ML model predicted total gallon demand volume. |
| **`model_version`** | `text` | `NOT NULL` | Model identifier (e.g. `'LightGBM v1.2 (Wacky Water Sales Table)'`). |
| **`created_at`** | `timestamptz` | Default `now()` | Timestamp when prediction was executed. |

---

## 5. `customer_addresses` Table
> **Module**: Distance Meter Calculation & Location Management  
> **Purpose**: Stores customer pinned delivery locations with GPS coordinates used to calculate Haversine meter distance from Libertad station hub (`7.5819, 122.4005`).

| Column Name | Data Type | Key / Constraint | Description |
| :--- | :--- | :--- | :--- |
| **`id`** | `bigint` / `uuid` | **Primary Key** | Unique location identifier. |
| **`customer_id`** | `uuid` | Foreign Key (`profiles.id`) | Customer owner ID. |
| **`label`** | `text` | `NOT NULL` | Address label (e.g. `'Home'`, `'Store 1'`). |
| **`area`** | `text` | `NOT NULL` | Barangay & municipality (e.g. `'Libertad, Tungawan'`). |
| **`latitude`** | `double precision` | `NOT NULL` | GPS Latitude for distance meter calculation. |
| **`longitude`** | `double precision` | `NOT NULL` | GPS Longitude for distance meter calculation. |
| **`created_at`** | `timestamptz` | Default `now()` | Timestamp when address was saved. |

---

## 6. `app_settings` Table
> **Module**: Editable Admin Delivery Fee Structure  
> **Purpose**: Stores configurable distance tier rates (**Base Range ₱5**, **RT Lim Range ₱10**, **Ipil Range ₱15**).

| Column Name | Data Type | Key / Constraint | Description |
| :--- | :--- | :--- | :--- |
| **`key`** | `text` | **Primary Key** | Setting key (`'delivery_tier_base'`, `'delivery_tier_rt_lim'`, `'delivery_tier_ipil'`). |
| **`value`** | `numeric` | `NOT NULL` | Configured fee amount in PHP (e.g. `5.0`, `10.0`, `15.0`). |
| **`updated_at`** | `timestamptz` | Default `now()` | Timestamp when fee rule was last edited by admin. |

---

## 7. `email_otps` Table
> **Module**: Email Verification (KYC Registration) & Forgot Password Reset  
> **Purpose**: Stores 6-digit email OTPs, hashed verification codes, failed attempt limits, expiration timers, and single-use password reset tokens.

| Column Name | Data Type | Key / Constraint | Description |
| :--- | :--- | :--- | :--- |
| **`id`** | `uuid` | **Primary Key** | Unique OTP request identifier (`gen_random_uuid()`). |
| **`email`** | `text` | `NOT NULL` | Recipient email address. |
| **`ip`** | `text` | `NOT NULL` | IP address of requester (for security rate-limiting). |
| **`code_hash`** | `text` | `NOT NULL` | SHA-256 hashed 6-digit OTP code (`000000` to `999999`). |
| **`attempts`** | `integer` | Default `0` | Failed verification attempts (invalidates OTP after 5 wrong tries). |
| **`expires_at`** | `timestamptz` | `NOT NULL` | Expiration timestamp (valid for 10 minutes). |
| **`verified_at`** | `timestamptz` | Optional | Timestamp when OTP code was successfully verified. |
| **`token_hash`** | `text` | Optional | SHA-256 hashed single-use token for password reset completion. |
| **`token_expires_at`** | `timestamptz` | Optional | Reset token expiration timestamp (valid for 15 minutes). |
| **`created_at`** | `timestamptz` | Default `now()` | Timestamp when OTP request was generated. |

---

## 8. `registration_attempts` Table
> **Module**: Security Rate-Limiting for Email Verification & Forgot Password  
> **Purpose**: Tracks IP and email request frequencies to prevent spam or brute-force OTP flooding.

| Column Name | Data Type | Key / Constraint | Description |
| :--- | :--- | :--- | :--- |
| **`id`** | `uuid` | **Primary Key** | Unique attempt identifier (`gen_random_uuid()`). |
| **`ip`** | `text` | `NOT NULL` | Requester IP address. |
| **`email`** | `text` | `NOT NULL` | Target email address. |
| **`created_at`** | `timestamptz` | Default `now()` | Timestamp of request attempt. |
