import 'dart:async';
import '../../services/translations.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../constants/service_areas.dart';
import '../../utils/validators.dart';
import '../../widgets/water_ripple_scaffold.dart';

class SavedLocationsScreen extends StatefulWidget {
  final bool isPicker;
  const SavedLocationsScreen({super.key, this.isPicker = false});

  @override
  State<SavedLocationsScreen> createState() => _SavedLocationsScreenState();
}

class _SavedLocationsScreenState extends State<SavedLocationsScreen> {
  static const LatLng _defaultCenter = LatLng(7.5995716, 122.4237811);

  final _mapController = MapController();
  final _labelController = TextEditingController();
  final Set<dynamic> _deletedIds = {};

  String? _selectedArea;
  LatLng? _pickedPoint;
  bool _isSaving = false;
  int _detectToken = 0;
  Timer? _detectDebounce;
  String? _areaHint;

  late Stream<List> _savedAddressesStream;

  Stream<List> _buildAddressesStream() {
    final customerId = Supabase.instance.client.auth.currentUser?.id;
    if (customerId == null) {
      return Stream.empty();
    }
    return Supabase.instance.client
        .from('customer_addresses')
        .stream(primaryKey: ['id'])
        .eq('customer_id', customerId)
        .order('created_at');
  }

  @override
  void initState() {
    super.initState();
    _savedAddressesStream = _buildAddressesStream();

    // When picking an address for an order the customer just chooses a saved
    // one, so do not ask for GPS or look anything up.
    if (!widget.isPicker) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _useCurrentLocation();
      });
    }
  }

  @override
  void dispose() {
    _detectDebounce?.cancel();
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _useCurrentLocation() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(tr('Please enable GPS / Location services on your device.')),
            ),
          );
        }
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(tr('Location permission was denied. Please allow location access.')),
            ),
          );
        }
        return;
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(tr('Locating current position...')),
            duration: Duration(milliseconds: 1200),
          ),
        );
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(accuracy: LocationAccuracy.high),
      );
      final point = LatLng(position.latitude, position.longitude);
      if (mounted) {
        setState(() => _pickedPoint = point);
        _mapController.move(point, 16);
        _scheduleDetect(point);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Color(0xFF10B981),
            content: Text(tr('Pinned to your current GPS location!')),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      debugPrint('Error getting current location: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Could not fetch GPS location: {0}', [e]))),
        );
      }
    }
  }

  String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'\(.*?\)'), ' ')
      .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
      .replaceAll(RegExp(r'\b(barangay|brgy)\b'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Matches OpenStreetMap names to a serviceable `<Barangay>, <Town>`.
  /// The town must match too, so "Poblacion" in Tungawan is never taken for
  /// "Poblacion, Ipil".
  String? _matchArea(List<String> candidates, String? town) {
    final townKey = town == null ? null : _norm(town);
    bool townOk(String area) {
      if (townKey == null || townKey.isEmpty) return true;
      final areaTown = _norm(area.split(',').last);
      return areaTown.contains(townKey) || townKey.contains(areaTown) ||
          (areaTown == 'r t lim' && townKey.contains('lim'));
    }

    final areas = serviceableAreas.where(townOk).toList();
    for (final c in candidates) {
      final nc = _norm(c);
      if (nc.isEmpty) continue;
      for (final area in areas) {
        if (_norm(area.split(',').first) == nc) return area;
      }
    }
    for (final c in candidates) {
      final nc = _norm(c);
      if (nc.length < 4) continue;
      for (final area in areas) {
        final na = _norm(area.split(',').first);
        if (na.length >= 4 && (na.contains(nc) || nc.contains(na))) return area;
      }
    }
    return null;
  }

  /// Waits until the customer stops tapping before asking OpenStreetMap
  /// (its usage policy allows about one request per second).
  void _scheduleDetect(LatLng point) {
    _detectDebounce?.cancel();
    setState(() => _areaHint = tr('Detecting barangay...'));
    _detectDebounce = Timer(Duration(milliseconds: 700), () => _detectArea(point));
  }

  Future<void> _detectArea(LatLng point) async {
    final token = ++_detectToken;

    String? matched;
    String? foundName;
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'format': 'jsonv2',
        'lat': point.latitude.toString(),
        'lon': point.longitude.toString(),
        'zoom': '16',
        'addressdetails': '1',
        'accept-language': 'en',
      });
      final response = await http
          .get(uri, headers: {'User-Agent': 'com.wackysmart.app (Wacky Water delivery)'})
          .timeout(Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final address = (data['address'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
        const keys = ['suburb', 'village', 'neighbourhood', 'quarter', 'hamlet', 'city_district', 'residential'];
        final candidates = <String>[
          for (final k in keys)
            if (address[k] is String) address[k] as String,
        ];
        final town = (address['town'] ?? address['municipality'] ?? address['city'] ?? address['county']) as String?;
        foundName = candidates.isEmpty ? null : candidates.first;
        matched = _matchArea(candidates, town);
      }
    } catch (e) {
      debugPrint('Barangay lookup failed: $e');
    }

    if (!mounted || token != _detectToken) return;
    setState(() {
      if (matched != null) {
        _selectedArea = matched;
        _areaHint = tr('Detected from your pinned location');
      } else if (foundName != null) {
        _areaHint =
        tr('Detected "{0}", which is not in the service list. Please choose your barangay.', [foundName]);
      } else {
        _areaHint = tr('Couldn\'t detect the barangay. Please choose it from the list.');
      }
    });
  }

  Future<void> _saveLocation() async {
    if (_pickedPoint == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Tap the map or use current location first.'))),
      );
      return;
    }
    final labelError = InputValidators.label(_labelController.text, fieldName: tr('Location label'));
    if (labelError != null) {
      InputErrorHandler.showErrorSnackBar(context, labelError);
      return;
    }
    if (_selectedArea == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr('Select the barangay so delivery routing can group it.')),
        ),
      );
      return;
    }

    setState(() => _isSaving = true);
    final customerId = Supabase.instance.client.auth.currentUser?.id;

    try {
      await Supabase.instance.client.from('customer_addresses').insert({
        'customer_id': customerId,
        'label': _labelController.text.trim(),
        'area': _selectedArea,
        'latitude': _pickedPoint!.latitude,
        'longitude': _pickedPoint!.longitude,
      });
      _labelController.clear();
      if (mounted) {
        setState(() {
          _pickedPoint = null;
          _selectedArea = null;
          _areaHint = null;
          _savedAddressesStream = _buildAddressesStream();
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Failed to save: {0}', [friendlyError(e)]))),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _confirmDeleteLocation(Map<String, dynamic> addr) async {
    final label = addr['label'] ?? tr('Location');
    final id = addr['id'];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(tr('Delete Saved Location?')),
        content: Text(
          tr('Are you sure you want to proceed?\n\nDeleting "{0}" cannot be undone.', [label]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(tr('Cancel'), style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(c, true),
            child: Text(tr('Delete'), style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      final deletedRows = await Supabase.instance.client
          .from('customer_addresses')
          .delete()
          .eq('id', id)
          .select();

      if (deletedRows.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: Colors.red,
              content: Text(
                tr('This location could not be deleted. It may already be removed.'),
              ),
            ),
          );
        }
        return;
      }

      if (mounted) {
        setState(() {
          _deletedIds.add(id);
          _savedAddressesStream = _buildAddressesStream();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: Colors.red,
            content: Text(tr('Location deleted successfully.')),
          ),
        );
      }
    } on PostgrestException catch (e) {
      if (mounted) {
        final msg = e.code == '23503'
            ? tr('This location is linked to an existing order and cannot be deleted.')
            : tr('Failed to delete location: {0}', [e.message]);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Failed to delete location: {0}', [e]))),
        );
      }
    }
  }

  Future<void> _confirmEditLocation(Map<String, dynamic> addr) async {
    final labelC = TextEditingController(text: addr['label'] ?? '');
    // An area that is not in the list (old spelling) stays unselected so it
    // is never silently changed to the first barangay.
    String? selectedArea = addr['area'] as String?;
    if (selectedArea != null && !serviceableAreas.contains(selectedArea)) {
      selectedArea = null;
    }

    final edited = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(tr('Edit Saved Location')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: labelC,
                  decoration: InputDecoration(
                    labelText: tr('Location Label'),
                    border: OutlineInputBorder(),
                  ),
                ),
                SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selectedArea,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: tr('Barangay / Area'),
                    border: OutlineInputBorder(),
                    helperText: selectedArea == null ? tr('Choose the barangay from the list') : null,
                  ),
                  items: serviceableAreas
                      .map((a) => DropdownMenuItem(value: a, child: Text(a)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => selectedArea = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr('Cancel'), style: TextStyle(color: Colors.black54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Color(0xFF0284C7),
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                if (selectedArea == null || InputValidators.label(labelC.text) != null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(tr('Enter a label and choose the barangay.'))),
                  );
                  return;
                }
                Navigator.pop(dialogContext, true);
              },
              child: Text(tr('Save Edits'), style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );

    if (edited == true && mounted) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(tr('Are you sure you want to proceed?')),
          content: Text(tr('Save changes to "{0}" ({1})?', [labelC.text.trim(), selectedArea])),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(tr('Cancel')),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Color(0xFF0284C7),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(c, true),
              child: Text(tr('Confirm'), style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );

      if (confirmed == true) {
        try {
          await Supabase.instance.client
              .from('customer_addresses')
              .update({
            'label': labelC.text.trim(),
            'area': selectedArea,
          })
              .eq('id', addr['id']);
          if (mounted) {
            setState(() {
              _savedAddressesStream = _buildAddressesStream();
            });
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                backgroundColor: Color(0xFF10B981),
                content: Text(tr('Location updated successfully.')),
              ),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(tr('Failed to update location: {0}', [e]))),
            );
          }
        }
      }
    }
    labelC.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return WaterRippleScaffold(
      appBar: AppBar(
        title: Text(widget.isPicker ? tr('Select delivery location') : tr('Delivery locations')),
      ),
      body: Column(
        children: [
          SizedBox(
            height: 260,
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: _defaultCenter,
                    initialZoom: 10.8,
                    onTap: (tapPosition, point) {
                      setState(() => _pickedPoint = point);
                      _scheduleDetect(point);
                    },
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.wackysmart.app',
                    ),
                    if (_pickedPoint != null)
                      MarkerLayer(
                        markers: [
                          Marker(
                            point: _pickedPoint!,
                            width: 40,
                            height: 40,
                            child: Icon(
                              Icons.location_pin,
                              color: Colors.red,
                              size: 36,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
                Positioned(
                  bottom: 12,
                  right: 12,
                  child: FloatingActionButton.small(
                    heroTag: 'current-location',
                    onPressed: _useCurrentLocation,
                    child: Icon(Icons.my_location),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: DropdownButtonFormField<String>(
              key: ValueKey(_selectedArea ?? ''),
              initialValue: _selectedArea,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: tr('Area / Barangay'),
                border: OutlineInputBorder(),
                isDense: true,
                helperText: _areaHint,
                helperMaxLines: 2,
              ),
              items: serviceableAreas
                  .map((area) => DropdownMenuItem(value: area, child: Text(area)))
                  .toList(),
              onChanged: (v) => setState(() => _selectedArea = v),
            ),
          ),
          Padding(
            padding: EdgeInsets.all(12.0),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _labelController,
                    maxLength: 40,
                    decoration: InputDecoration(
                      labelText: tr('Label (e.g. Home, Lola\'s house)'),
                      border: OutlineInputBorder(),
                      isDense: true,
                      counterText: '',
                    ),
                  ),
                ),
                SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _isSaving ? null : _saveLocation,
                  child: _isSaving
                      ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                      : Text(tr('Save')),
                ),
              ],
            ),
          ),
          Divider(height: 1),
          Expanded(
            child: StreamBuilder<List>(
              stream: _savedAddressesStream,
              builder: (context, snapshot) {
                final addresses = (snapshot.data ?? [])
                    .where((a) => !_deletedIds.contains(a['id']))
                    .toList();
                if (addresses.isEmpty) {
                  return Center(child: Text(tr('No saved locations yet.')));
                }
                return ListView.builder(
                  itemCount: addresses.length,
                  itemBuilder: (context, index) {
                    final addr = addresses[index];
                    return ListTile(
                      leading: Icon(Icons.location_on_outlined),
                      title: Text(addr['label'] ?? tr('Unnamed')),
                      subtitle: Text(addr['area'] ?? tr('No area set')),
                      onTap: () {
                        if (widget.isPicker) {
                          Navigator.pop(context, addr);
                        } else {
                          final lat = (addr['latitude'] as num?)?.toDouble();
                          final lng = (addr['longitude'] as num?)?.toDouble();
                          if (lat != null && lng != null) {
                            final point = LatLng(lat, lng);
                            setState(() {
                              _pickedPoint = point;
                              _selectedArea = addr['area']?.toString();
                            });
                            _mapController.move(point, 16);
                          }
                        }
                      },
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: Icon(
                              Icons.edit_outlined,
                              color: Color(0xFF0284C7),
                            ),
                            onPressed: () => _confirmEditLocation(addr),
                          ),
                          IconButton(
                            icon: Icon(
                              Icons.delete_outline,
                              color: Colors.red,
                            ),
                            onPressed: () => _confirmDeleteLocation(addr),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}