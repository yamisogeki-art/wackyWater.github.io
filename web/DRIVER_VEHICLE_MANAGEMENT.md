# Driver Vehicle Assignment Documentation

This document explains how **Vehicle Assignment** works in the Admin Panel and Driver App for Wacky Water.

---

## 1. Available Vehicle Fleet Options
The admin can assign one of three delivery fleet vehicles to each driver:
1. **L300** — L300 Water Delivery Truck
2. **Bungo** — Bungo Delivery Vehicle
3. **Bitcho** — Bitcho Mini Water Truck

---

## 2. Database Schema (`profiles` Table)
Vehicle assignments are stored in the Supabase PostgreSQL database under the `profiles` table:

| Column Name | Data Type | Default Value | Description |
| :--- | :--- | :--- | :--- |
| **`vehicle`** | `text` | `'L300'` | Stores the assigned vehicle name (`'L300'`, `'Bungo'`, or `'Bitcho'`). |

---

## 3. How Admin Assigns or Changes Vehicles (`admin_drivers_screen.dart`)

### A. Assigning a Vehicle During Driver Creation
1. Go to **Admin Panel** -> Open Side Drawer -> Tap **Drivers**.
2. Tap the floating **Add Driver** button.
3. In the modal form, fill in **Full Name**, **Email Address**, **Phone Number**, **Password**, and select an **Assigned Vehicle** (`L300`, `Bungo`, or `Bitcho`) from the dropdown.
4. Tap **Create Driver Account**.

### B. Editing an Assigned Vehicle for an Existing Driver
1. Go to **Admin Panel** -> Tap **Drivers**.
2. Locate the driver's card in the list.
3. Tap the **Edit** icon (blue pencil icon) on the right side of the driver card.
4. Select a new vehicle from the **Assigned Vehicle** dropdown menu.
5. Tap **Save Changes**. The updated vehicle is saved to `profiles.vehicle` immediately.

---

## 4. How Vehicles Appear in the Driver App (`driver_profile_tab.dart`)
1. When a driver logs into the Wacky Water mobile app and taps the **Profile** tab, the app queries `profiles.vehicle`.
2. The assigned vehicle name is displayed inside the **Assigned Vehicle** card on the driver's profile screen.
