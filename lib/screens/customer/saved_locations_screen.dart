import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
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
  static const LatLng _defaultCenter = LatLng(7.6800, 122.4800);

  final _mapController = MapController();
  final _labelController = TextEditingController();
  final Set<dynamic> _deletedIds = {};

  String? _selectedArea;
  LatLng? _pickedPoint;
  bool _isSaving = false;
  int _detectToken = 0;
  String? _areaHint;

  late Stream<List> _savedAddressesStream;

  Stream<List> _buildAddressesStream() {
    final customerId = Supabase.instance.client.auth.currentUser?.id;
    if (customerId == null) {
      return const Stream.empty();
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

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _useCurrentLocation();
    });
  }

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _useCurrentLocation() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Please enable GPS / Location services on your device.'),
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
            const SnackBar(
              content: Text('Location permission was denied. Please allow location access.'),
            ),
          );
        }
        return;
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Locating current position...'),
            duration: Duration(milliseconds: 1200),
          ),
        );
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      );
      final point = LatLng(position.latitude, position.longitude);
      if (mounted) {
        setState(() => _pickedPoint = point);
        _mapController.move(point, 16);
        _detectArea(point);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF10B981),
            content: Text('Pinned to your current GPS location!'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      debugPrint('Error getting current location: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not fetch GPS location: $e')),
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

  String? _matchArea(List<String> candidates) {
    for (final c in candidates) {
      final nc = _norm(c);
      if (nc.isEmpty) continue;
      for (final area in serviceableAreas) {
        if (_norm(area.toString()) == nc) return area.toString();
      }
    }
    for (final c in candidates) {
      final nc = _norm(c);
      if (nc.length < 4) continue;
      for (final area in serviceableAreas) {
        final na = _norm(area.toString());
        if (na.length >= 4 && (na.contains(nc) || nc.contains(na))) {
          return area.toString();
        }
      }
    }
    return null;
  }

  Future<void> _detectArea(LatLng point) async {
    final token = ++_detectToken;
    setState(() => _areaHint = 'Detecting barangay...');

    String? matched;
    String? foundName;
    try {
      final client = HttpClient()
        ..userAgent = 'com.wackysmart.app'
        ..connectionTimeout = const Duration(seconds: 8);
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'format': 'jsonv2',
        'lat': point.latitude.toString(),
        'lon': point.longitude.toString(),
        'zoom': '16',
        'addressdetails': '1',
        'accept-language': 'en',
      });
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(const Duration(seconds: 10));
      final body = await response.transform(utf8.decoder).join();
      client.close();

      if (response.statusCode == 200) {
        final data = jsonDecode(body) as Map<String, dynamic>;
        final address =
            (data['address'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
        const keys = [
          'suburb',
          'village',
          'neighbourhood',
          'quarter',
          'hamlet',
          'city_district',
          'residential',
        ];
        final candidates = <String>[
          for (final k in keys)
            if (address[k] is String) address[k] as String,
        ];
        foundName = candidates.isEmpty ? null : candidates.first;
        matched = _matchArea(candidates);
      }
    } catch (e) {
      debugPrint('Barangay lookup failed: $e');
    }

    if (!mounted || token != _detectToken) return;
    setState(() {
      if (matched != null) {
        _selectedArea = matched;
        _areaHint = 'Detected from your pinned location';
      } else if (foundName != null) {
        _areaHint =
        'Detected "$foundName", which is not in the service list. Please choose your barangay.';
      } else {
        _areaHint = "Couldn't detect the barangay. Please choose it from the list.";
      }
    });
  }

  Future<void> _saveLocation() async {
    if (_pickedPoint == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tap the map or use current location first.')),
      );
      return;
    }
    final labelError =
    InputValidators.alphanumeric(_labelController.text, fieldName: 'Location label');
    if (labelError != null) {
      InputErrorHandler.showErrorSnackBar(context, labelError);
      return;
    }
    if (_selectedArea == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Select the barangay so delivery routing can group it.'),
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
          SnackBar(content: Text('Failed to save: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _confirmDeleteLocation(Map<String, dynamic> addr) async {
    final label = addr['label'] ?? 'Location';
    final id = addr['id'];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Delete Saved Location?'),
        content: Text(
          'Are you sure you want to proceed?\n\nDeleting "$label" cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete', style: TextStyle(fontWeight: FontWeight.bold)),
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
            const SnackBar(
              backgroundColor: Colors.red,
              content: Text(
                'Delete blocked or location no longer exists. Check RLS delete policy.',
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
          const SnackBar(
            backgroundColor: Colors.red,
            content: Text('Location deleted successfully.'),
          ),
        );
      }
    } on PostgrestException catch (e) {
      if (mounted) {
        final msg = e.code == '23503'
            ? 'This location is linked to an existing order and cannot be deleted.'
            : 'Failed to delete location: ${e.message}';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to delete location: $e')),
        );
      }
    }
  }

  Future<void> _confirmEditLocation(Map<String, dynamic> addr) async {
    final labelC = TextEditingController(text: addr['label'] ?? '');
    String selectedArea = addr['area'] ?? serviceableAreas.first;
    if (!serviceableAreas.contains(selectedArea)) {
      selectedArea = serviceableAreas.first;
    }

    final edited = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Edit Saved Location'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: labelC,
                  decoration: const InputDecoration(
                    labelText: 'Location Label',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selectedArea,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Barangay / Area',
                    border: OutlineInputBorder(),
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
              child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0284C7),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save Edits', style: TextStyle(fontWeight: FontWeight.bold)),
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
          title: const Text('Are you sure you want to proceed?'),
          content: Text('Save changes to "${labelC.text.trim()}" ($selectedArea)?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0284C7),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Confirm', style: TextStyle(fontWeight: FontWeight.bold)),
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
              const SnackBar(
                backgroundColor: Color(0xFF10B981),
                content: Text('Location updated successfully.'),
              ),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Failed to update location: $e')),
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
        title: Text(widget.isPicker ? 'Select delivery location' : 'Delivery locations'),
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
                      _detectArea(point);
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
                            child: const Icon(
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
                    child: const Icon(Icons.my_location),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: DropdownButtonFormField<String>(
              key: ValueKey(_selectedArea ?? ''),
              initialValue: _selectedArea,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Area / Barangay',
                border: const OutlineInputBorder(),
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
            padding: const EdgeInsets.all(12.0),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _labelController,
                    inputFormatters: [InputFormatters.alphanumeric],
                    decoration: const InputDecoration(
                      labelText: 'Label (e.g. Home, Store 1)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _isSaving ? null : _saveLocation,
                  child: _isSaving
                      ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                      : const Text('Save'),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: StreamBuilder<List>(
              stream: _savedAddressesStream,
              builder: (context, snapshot) {
                final addresses = (snapshot.data ?? [])
                    .where((a) => !_deletedIds.contains(a['id']))
                    .toList();
                if (addresses.isEmpty) {
                  return const Center(child: Text('No saved locations yet.'));
                }
                return ListView.builder(
                  itemCount: addresses.length,
                  itemBuilder: (context, index) {
                    final addr = addresses[index];
                    return ListTile(
                      leading: const Icon(Icons.location_on_outlined),
                      title: Text(addr['label'] ?? 'Unnamed'),
                      subtitle: Text(addr['area'] ?? 'No area set'),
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
                            icon: const Icon(
                              Icons.edit_outlined,
                              color: Color(0xFF0284C7),
                            ),
                            onPressed: () => _confirmEditLocation(addr),
                          ),
                          IconButton(
                            icon: const Icon(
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