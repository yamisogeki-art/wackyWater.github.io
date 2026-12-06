/// The only barangays WackySmart delivers to. Kept in one place so the
/// customer address form and the admin delivery-schedule routing logic
/// can never disagree about what counts as a serviceable area.
///
/// Tungawan is the full base-of-operations municipality. R.T. Lim and
/// Ipil are limited to their town center plus the barangays along the
/// Tungawan-Ipil highway corridor - remote/upland barangays too hard
/// for an L300 truck to reach are intentionally excluded.
///
/// The same list is stored in the `service_areas` table (see
/// supabase/01_wackysmart_update.sql); the server checks orders against it.
/// Keep both in sync. Spellings are saved into orders, so do not rename an
/// entry without also updating the rows that use it.
library;

const String kTungawan = 'Tungawan';
const String kRtLim = 'R.T. Lim';
const String kIpil = 'Ipil';

/// Where the refilling station is (used as the default area for walk-in sales).
const String kStationArea = 'Libertad (Poblacion), Tungawan';

const List<String> tungawanBarangays = [
  'Baluran',
  'Batungan',
  'Cayamcam',
  'Datu Tumanggong',
  'Gaycon',
  'Langon',
  'Libertad (Poblacion)',
  'Linguisan',
  'Little Margos',
  'Loboc',
  'Looc-labuan',
  'Lower Tungawan',
  'Masao',
  'San Isidro',
  'San Pedro',
  'San Vicente',
  'Santo Niño',
  'Sisay',
  'Taglibas',
  'Tigbanuang',
  'Tigbucay',
  'Tigpalay',
  'Timbabauan',
  'Tobu-Tubo',
  'Upper Tungawan',
];

const List<String> rtLimBarangays = [
  'Pres. Roxas (Poblacion)',
  'Don Perfecto',
  'Katipunan',
  'Ali Alsree',
  'San Fernandino',
  'Malubal',
  'Santo Rosario',
  'Silingan',
  'Surabay',
  'San Antonio',
  'Siawang',
  'Magsaysay',
];

const List<String> ipilBarangays = [
  'Poblacion',
  'Ipil Heights',
  'Lower Ipil Heights',
  'Doña Josefa',
  'Don Andres',
  'Bangkerohan',
  'Bacalan',
  'Bulu-an',
  'Caparan',
  'Makilas',
  'Lower Taway',
  'Labi',
];

/// Flat, dropdown-ready list: `<Barangay>, <Municipality>` so areas with
/// the same barangay name in different towns never collide.
final List<String> serviceableAreas = [
  for (final b in tungawanBarangays) '$b, $kTungawan',
  for (final b in rtLimBarangays) '$b, $kRtLim',
  for (final b in ipilBarangays) '$b, $kIpil',
];

/// "Bacalan, Ipil" -> "Ipil". Returns null when the text has no known town.
String? municipalityOf(String? area) {
  if (area == null) return null;
  final parts = area.split(',');
  final town = parts.last.trim().toLowerCase();
  if (town == 'ipil') return kIpil;
  if (town == 'r.t. lim' || town == 'rt lim' || town.startsWith('roseller')) return kRtLim;
  if (town == 'tungawan') return kTungawan;
  return null;
}

bool isServiceable(String? area) => area != null && serviceableAreas.contains(area.trim());
