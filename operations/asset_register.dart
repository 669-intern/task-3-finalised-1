import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/styles.dart';

class AssetRegisterPage extends StatefulWidget {
  final Map<String, dynamic> report;

  const AssetRegisterPage({super.key, required this.report});

  @override
  State<AssetRegisterPage> createState() => _AssetRegisterPageState();
}

enum _AssetSortColumn { assetId, assetName, quantity }

class _AssetRegisterPageState extends State<AssetRegisterPage> {
  static const _uiText = Color(0xFF28313C);
  static const _uiMuted = Color(0xFF687482);
  static const _uiSurface = Color(0xFFF5F7F9);
  static const _uiHeader = Color(0xFFEDF0F4);
  static const _uiSelected = Color(0xFFFFF1F2);
  static const _uiDuration = Duration(milliseconds: 250);
  static const _uiCurve = Curves.easeInOutCubic;

  final SupabaseClient _supabase = Supabase.instance.client;
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _assets = [];
  List<Map<String, dynamic>> _categories = [];
  List<Map<String, dynamic>> _subcategories = [];
  final Set<String> _expandedAssets = <String>{};
  final Map<String, List<Map<String, dynamic>>> _mediaByAsset = {};
  final Map<String, Future<String>> _thumbnailUrls = {};
  bool _mediaLoading = false;
  String? _mediaError;
  String? _propertyName;
  static const _mediaBucket = 'asset-attachments';
  static const _mediaTypes = <String, String>{
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
    'mp4': 'video/mp4',
    'mov': 'video/quicktime',
    'webm': 'video/webm',
  };
  bool _loading = true;
  bool _categoriesLoading = true;
  bool _saving = false;
  bool _openingCategories = false;
  bool _openingAsset = false;
  bool _canViewCategories = false;
  bool _canAddCategories = false;
  bool _canEditCategories = false;
  bool _canDeleteCategories = false;
  String? _error;
  String? _categoryError;
  // Asset register is property-wide, not monthly snapshot data.
  // Status cards are multi-select filters.
  static const List<String> _statuses = ['Active', 'Down', 'Spare', 'Retired'];
  static const List<String> _criticalities = ['High', 'Medium', 'Low'];
  static const List<String> _pmFrequencies = ['Monthly', 'Quarterly', 'Yearly'];
  final Set<String> _selectedStatuses = <String>{};
  // Null means show all main categories or subcategories.
  String? _selectedCategory;
  String? _selectedSubcategory;
  bool _categoryMenuOpen = false;
  String? _expandedCategory;
  _AssetSortColumn _sortColumn = _AssetSortColumn.assetId;
  bool _sortAscending = true;
  static final RegExp _naturalSortParts = RegExp(r'\d+|\D+');

  // Legacy records can still have a subcategory saved in the category field.
  // Group these for filtering only; no existing Supabase values are changed.
  static const Map<String, String> _legacyMainCategories = {
    'air-conditioning equipment': 'Air-Conditioning Equipment',
    'pump equipment': 'Pump Equipment',
    'mechanical ventilation systems': 'Mechanical Ventilation Systems',
    'fire protection system': 'Fire Protection Systems',
    'fire protection systems': 'Fire Protection Systems',
    'aircond': 'Air-Conditioning Equipment',
    'air conditioning': 'Air-Conditioning Equipment',
    'air-conditioning': 'Air-Conditioning Equipment',
    'sprinkler pump': 'Pump Equipment',
    'suction pump': 'Pump Equipment',
    'mechanical ventilation system': 'Mechanical Ventilation Systems',
    'fire alarm system': 'Fire Protection Systems',
    'fire damper': 'Fire Protection Systems',
    'fire extinguisher': 'Fire Protection Systems',
    'fireman intercom': 'Fire Protection Systems',
    'co2': 'Fire Protection Systems',
    'hose reel system': 'Fire Protection Systems',
    'hydrant system': 'Fire Protection Systems',
    'sprinkler system': 'Fire Protection Systems',
    'lr level': 'Pump Equipment',
    'wet riser': 'Pump Equipment',
    'wet riser system': 'Fire Protection Systems',
  };

  String get _siteId => widget.report['site_id'].toString();
  String get _reportId => widget.report['id'].toString();
  bool get _readOnly => widget.report['status'] != 'draft';

  String _mainCategoryFor(Map<String, dynamic> asset) {
    final category = asset['category']?.toString().trim() ?? '';
    if (category.isEmpty) return 'Uncategorised';
    // Prefer a configured main category over a legacy alias, matching Supabase.
    for (final name in _mainCategories) {
      if (name.trim().toLowerCase() == category.toLowerCase()) return name;
    }
    return _legacyMainCategories[category.toLowerCase()] ?? category;
  }

  String? _subcategoryFor(Map<String, dynamic> asset) {
    final saved = asset['subcategory']?.toString().trim() ?? '';
    if (saved.isNotEmpty) return saved;

    // Legacy categories such as Fire Alarm System are treated as
    // subcategories in the filter until their records are reclassified.
    final category = asset['category']?.toString().trim() ?? '';
    final main = _mainCategoryFor(asset);
    if (category.isNotEmpty && category.toLowerCase() != main.toLowerCase()) {
      return category;
    }
    return null;
  }

  List<String> get _mainCategories => _categories
      .map((row) => row['name']?.toString() ?? '')
      .where((name) => name.isNotEmpty)
      .toList();

  List<String> _subcategoriesFor(String mainCategory) {
    String? categoryId;
    for (final category in _categories) {
      if (category['name']?.toString() == mainCategory) {
        categoryId = category['id']?.toString();
        break;
      }
    }
    if (categoryId == null) return [];

    return _subcategories
        .where((row) => row['category_id']?.toString() == categoryId)
        .map((row) => row['name']?.toString() ?? '')
        .where((name) => name.isNotEmpty)
        .toList();
  }

  void _chooseCategory(String? mainCategory, [String? subcategory]) {
    setState(() {
      _selectedCategory = mainCategory;
      _selectedSubcategory = subcategory;
      _expandedCategory = mainCategory;
      _categoryMenuOpen = false;
    });
  }

  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _selectedStatuses.clear();
      _selectedCategory = null;
      _selectedSubcategory = null;
      _expandedCategory = null;
      _categoryMenuOpen = false;
    });
  }

  void _sortBy(_AssetSortColumn column) {
    setState(() {
      if (_sortColumn == column) {
        _sortAscending = !_sortAscending;
      } else {
        _sortColumn = column;
        _sortAscending = true;
      }
    });
  }

  // Compare digit groups numerically so, for example, AC-9 precedes AC-10.
  int _compareNatural(String left, String right) {
    final a = _naturalSortParts.allMatches(left.toLowerCase()).toList();
    final b = _naturalSortParts.allMatches(right.toLowerCase()).toList();

    for (var i = 0; i < min(a.length, b.length); i++) {
      final aPart = a[i].group(0)!;
      final bPart = b[i].group(0)!;
      final aNumber = BigInt.tryParse(aPart);
      final bNumber = BigInt.tryParse(bPart);
      final comparison = aNumber != null && bNumber != null
          ? aNumber.compareTo(bNumber)
          : aPart.compareTo(bPart);
      if (comparison != 0) return comparison;
    }

    final lengthComparison = a.length.compareTo(b.length);
    return lengthComparison != 0
        ? lengthComparison
        : left.toLowerCase().compareTo(right.toLowerCase());
  }

  int _compareAssets(Map<String, dynamic> a, Map<String, dynamic> b) {
    final aId = a['asset_id']?.toString() ?? '';
    final bId = b['asset_id']?.toString() ?? '';
    final int comparison;

    switch (_sortColumn) {
      case _AssetSortColumn.assetId:
        comparison = _compareNatural(aId, bId);
        break;
      case _AssetSortColumn.assetName:
        comparison = (a['asset_item']?.toString() ?? '')
            .toLowerCase()
            .compareTo((b['asset_item']?.toString() ?? '').toLowerCase());
        break;
      case _AssetSortColumn.quantity:
        final aQty = int.tryParse(a['qty']?.toString() ?? '') ?? 0;
        final bQty = int.tryParse(b['qty']?.toString() ?? '') ?? 0;
        comparison = aQty.compareTo(bQty);
        break;
    }

    if (comparison != 0) return _sortAscending ? comparison : -comparison;

    // Keep ties deterministic when filtering or refreshing.
    final idComparison = _compareNatural(aId, bId);
    if (idComparison != 0) return idComparison;
    return (a['id']?.toString() ?? '').compareTo(b['id']?.toString() ?? '');
  }

  List<Map<String, dynamic>> get _filteredAssets {
    final query = _searchController.text.trim().toLowerCase();

    final filtered = _assets.where((asset) {
      final status = asset['status']?.toString() ?? 'Active';

      if (_selectedStatuses.isNotEmpty && !_selectedStatuses.contains(status)) {
        return false;
      }

      if (_selectedCategory != null &&
          _mainCategoryFor(asset) != _selectedCategory) {
        return false;
      }
      if (_selectedSubcategory != null &&
          _subcategoryFor(asset) != _selectedSubcategory) {
        return false;
      }

      if (query.isEmpty) return true;

      final searchable = [
        asset['asset_id'],
        asset['asset_item'],
        asset['category'],
        asset['subcategory'],
        asset['location'],
        asset['brand_model'],
        asset['manufacturer_brand'],
        asset['manufacturer'],
        asset['model_number'],
        asset['serial_number'],
        asset['year_manufactured'],
        asset['power_specs'],
        asset['building'],
        asset['floor_room_zone'],
        asset['assigned_team'],
        asset['criticality'],
        asset['initial_run_hours'],
        asset['pm_frequency'],
        asset['key_spare_parts'],
        asset['loto_procedure_id'],
        asset['capacity_rating'],
        asset['remarks'],
      ].whereType<Object>().join(' ').toLowerCase();

      return searchable.contains(query);
    }).toList();

    filtered.sort(_compareAssets);
    return filtered;
  }

  int _statusCount(String status) => _assets
      .where((asset) => (asset['status']?.toString() ?? 'Active') == status)
      .length;

  void _toggleStatus(String? status) {
    setState(() {
      if (status == null) {
        _selectedStatuses.clear();
      } else if (!_selectedStatuses.add(status)) {
        _selectedStatuses.remove(status);
      }
    });
  }

  @override
  void initState() {
    super.initState();

    if (widget.report['site_id'] == null || widget.report['id'] == null) {
      _loading = false;
      _categoriesLoading = false;
      _error = 'The property or monthly report ID is missing.';
    } else {
      _loadAssets();
      _loadCategories();
    }
  }

  @override
  void didUpdateWidget(covariant AssetRegisterPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.report['site_id']?.toString() !=
        widget.report['site_id']?.toString()) {
      _assets = [];
      _expandedAssets.clear();
      _mediaByAsset.clear();
      _thumbnailUrls.clear();
      _mediaError = null;
      _propertyName = null;
      _categories = [];
      _subcategories = [];
      _canViewCategories = false;
      _canAddCategories = false;
      _canEditCategories = false;
      _canDeleteCategories = false;
      _selectedCategory = null;
      _selectedSubcategory = null;
      _expandedCategory = null;
      _categoryMenuOpen = false;
      _selectedStatuses.clear();
      _searchController.clear();
      if (widget.report['site_id'] == null || widget.report['id'] == null) {
        _loading = false;
        _categoriesLoading = false;
        _error = 'The property or monthly report ID is missing.';
      } else {
        _loadAssets();
        _loadCategories();
      }
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadAssets() async {
    final requestedSite = _siteId;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final result = await _supabase
          .from('asset_register')
          .select()
          .eq('site_id', requestedSite)
          .order('asset_id');

      if (!mounted || _siteId != requestedSite) return;

      setState(() {
        _assets = List<Map<String, dynamic>>.from(result);
        _expandedAssets.retainAll(
          _assets.map((a) => a['id'].toString()).toSet(),
        );
        // Keep the filter valid if the selected asset is edited or deleted.
        if (_selectedCategory != null &&
            !_assets.any(
              (asset) => _mainCategoryFor(asset) == _selectedCategory,
            )) {
          _selectedCategory = null;
          _selectedSubcategory = null;
        } else if (_selectedSubcategory != null &&
            !_assets.any(
              (asset) =>
                  _mainCategoryFor(asset) == _selectedCategory &&
                  _subcategoryFor(asset) == _selectedSubcategory,
            )) {
          _selectedSubcategory = null;
        }
        _loading = false;
      });
      await _loadMedia(requestedSite);
    } catch (e) {
      if (!mounted || _siteId != requestedSite) return;

      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadCategories() async {
    if (!mounted) return;
    final requestedSite = _siteId;
    setState(() {
      _categoriesLoading = true;
      _categoryError = null;
    });

    List<Map<String, dynamic>> loadedCategories = [];
    List<Map<String, dynamic>> loadedSubcategories = [];
    String? loadError;
    final permissions = <String, bool>{};

    try {
      final categoryRows = await _supabase
          .from('asset_categories')
          .select('id, name, sort_order, asset_id_prefix')
          .eq('site_id', requestedSite)
          .eq('is_active', true)
          .order('sort_order')
          .order('name');
      loadedCategories = List<Map<String, dynamic>>.from(categoryRows);

      final categoryIds = loadedCategories
          .map((row) => row['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
      if (categoryIds.isNotEmpty) {
        final subcategoryRows = await _supabase
            .from('asset_subcategories')
            .select('id, category_id, name, sort_order, asset_id_prefix')
            .inFilter('category_id', categoryIds)
            .eq('is_active', true)
            .order('sort_order')
            .order('name');
        loadedSubcategories = List<Map<String, dynamic>>.from(subcategoryRows);
      }
    } catch (e) {
      loadError = e.toString();
    }

    // Use the same property-scoped permissions as Supabase RLS.
    try {
      const actions = ['view', 'add', 'edit', 'delete'];
      final results = await Future.wait(
        actions.map(
          (action) async => await _supabase.rpc(
            'asset_category_permission',
            params: {'p_site_id': requestedSite, 'p_action': action},
          ),
        ),
      );
      for (var i = 0; i < actions.length; i++) {
        permissions[actions[i]] = results[i] == true;
      }
    } catch (e) {
      // Fail closed rather than enabling actions without authorization.
      loadError ??= e.toString();
    }

    if (!mounted || _siteId != requestedSite) return;
    setState(() {
      _categories = permissions['view'] == true ? loadedCategories : [];
      _subcategories = permissions['view'] == true ? loadedSubcategories : [];
      _canViewCategories = permissions['view'] == true;
      _canAddCategories = permissions['add'] == true;
      _canEditCategories = permissions['edit'] == true;
      _canDeleteCategories = permissions['delete'] == true;
      _categoriesLoading = false;
      _categoryError = loadError;
    });
  }

  String? get _categoryStatusMessage {
    if (_categoriesLoading) return 'Loading categories...';
    if (_categoryError != null) {
      return 'Could not load categories: $_categoryError';
    }
    if (!_canViewCategories) {
      return 'You do not have permission to view categories for this property.';
    }
    if (_mainCategories.isEmpty) {
      return _canAddCategories && !_readOnly
          ? 'No main categories yet. Open Edit Categories to add the first one.'
          : 'No main categories have been configured for this property.';
    }
    return null;
  }

  Future<void> _editAsset([Map<String, dynamic>? asset]) async {
    if (_readOnly || _saving || _openingAsset) return;
    if (_categoriesLoading || _categoryError != null || !_canViewCategories) {
      _message(
        _categoryStatusMessage ?? 'Categories are unavailable.',
        error: !_categoriesLoading,
      );
      return;
    }
    if (asset == null && _mainCategories.isEmpty) {
      _message(_categoryStatusMessage ?? 'Add a main category first.');
      if (_canAddCategories) await _editCategories();
      return;
    }

    final requestedSite = _siteId;
    final requestedReport = _reportId;
    // The property's name comes from the selected monthly report's site_id.
    // No editable or separately stored property name is introduced.
    _openingAsset = true;
    String propertyName;
    try {
      final property = await _supabase
          .from('property_sites')
          .select('site_name')
          .eq('id', requestedSite)
          .maybeSingle();
      if (!mounted ||
          _siteId != requestedSite ||
          _reportId != requestedReport ||
          _readOnly) {
        return;
      }
      final name = _display(property?['site_name']);
      if (name == null) {
        _message('The monthly report property is unavailable.', error: true);
        return;
      }
      propertyName = name;
    } catch (e) {
      if (mounted && _siteId == requestedSite && _reportId == requestedReport) {
        _message('Could not load the monthly report property: $e', error: true);
      }
      return;
    } finally {
      _openingAsset = false;
    }

    final formKey = GlobalKey<FormState>();
    final isEditing = asset != null;
    final item = TextEditingController(
      text: asset?['asset_item']?.toString() ?? '',
    );
    final qty = TextEditingController(text: asset?['qty']?.toString() ?? '1');
    final oldBrand = _display(asset?['brand_model']);
    final oldManufacturer =
        _display(asset?['manufacturer_brand']) ??
        _display(asset?['manufacturer']);
    final oldModel = _display(asset?['model_number']);
    final legacyBrand =
        oldManufacturer == null && oldModel == null && oldBrand != null;
    final manufacturer = TextEditingController(
      text: oldManufacturer ?? (legacyBrand ? oldBrand : null) ?? '',
    );
    final model = TextEditingController(text: oldModel ?? '');
    final serial = TextEditingController(
      text: asset?['serial_number']?.toString() ?? '',
    );
    final year = TextEditingController(
      text: asset?['year_manufactured']?.toString() ?? '',
    );
    final power = TextEditingController(
      text: asset?['power_specs']?.toString() ?? '',
    );
    final capacity = TextEditingController(
      text: asset?['capacity_rating']?.toString() ?? '',
    );
    final oldLocation = _display(asset?['location']);
    final oldBuilding = _display(asset?['building']);
    final oldZone = _display(asset?['floor_room_zone']);
    final legacyLocation =
        oldBuilding == null && oldZone == null && oldLocation != null;
    final building = TextEditingController(text: oldBuilding ?? '');
    final zone = TextEditingController(
      text: oldZone ?? (legacyLocation ? oldLocation : null) ?? '',
    );
    final team = TextEditingController(
      text: asset?['assigned_team']?.toString() ?? '',
    );
    final hours = TextEditingController(
      text: asset?['initial_run_hours']?.toString() ?? '',
    );
    final parts = TextEditingController(
      text: asset?['key_spare_parts']?.toString() ?? '',
    );
    final loto = TextEditingController(
      text: asset?['loto_procedure_id']?.toString() ?? '',
    );
    final remarks = TextEditingController(
      text: asset?['remarks']?.toString() ?? '',
    );
    final controllers = [
      item,
      qty,
      manufacturer,
      model,
      serial,
      year,
      power,
      capacity,
      building,
      zone,
      team,
      hours,
      parts,
      loto,
      remarks,
    ];

    String status = asset?['status']?.toString() ?? 'Active';
    String? criticality = _display(asset?['criticality']);
    String? pmFrequency = _display(asset?['pm_frequency']);
    String? selectedMainCategory = asset == null
        ? null
        : _mainCategoryFor(asset);
    String? selectedSubcategory = asset == null ? null : _subcategoryFor(asset);
    final availableMainCategories = <String>{
      ..._mainCategories,
      ?selectedMainCategory,
    }.toList();
    const sectionNames = [
      'Identification',
      'Equipment Specifications',
      'Location & Ownership',
      'Maintenance & Parts',
      'Notes / Condition',
    ];
    final openSections = <String>{sectionNames.first};

    try {
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            Widget section(String name, IconData icon, List<Widget> children) {
              final expanded = openSections.contains(name);

              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: AppColors.white,
                  border: Border.all(color: AppColors.border),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        if (expanded) FocusScope.of(context).unfocus();
                        setDialogState(() {
                          if (expanded) {
                            openSections.remove(name);
                          } else {
                            openSections.add(name);
                          }
                        });
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            Icon(icon, size: 20, color: AppColors.red),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                name,
                                style: const TextStyle(
                                  color: AppColors.black,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            _expandArrow(
                              expanded,
                              size: 24,
                              color: AppColors.grey,
                            ),
                          ],
                        ),
                      ),
                    ),
                    // Keep all FormFields mounted so collapsed sections still
                    // retain input and participate in validation.
                    _animatedReveal(
                      expanded: expanded,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: children,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }

            Widget readOnlyField(String label, String value) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: InputDecorator(
                  decoration: InputDecoration(labelText: label),
                  child: Text(value),
                ),
              );
            }

            Widget optionalDropdown(
              String label,
              String? value,
              List<String> choices,
              ValueChanged<String?> onChanged,
            ) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: DropdownButtonFormField<String>(
                  initialValue: value ?? '',
                  isExpanded: true,
                  decoration: InputDecoration(labelText: label),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('Not specified'),
                    ),
                    for (final choice in choices)
                      DropdownMenuItem(value: choice, child: Text(choice)),
                  ],
                  onChanged: (v) {
                    setDialogState(() => onChanged(v == '' ? null : v));
                  },
                ),
              );
            }

            return AlertDialog(
              backgroundColor: AppColors.white,
              surfaceTintColor: Colors.transparent,
              title: Text(
                isEditing ? 'Edit Asset' : 'Register New Asset',
                style: const TextStyle(
                  color: AppColors.black,
                  fontWeight: FontWeight.bold,
                ),
              ),
              content: SizedBox(
                width: 620,
                child: SingleChildScrollView(
                  child: Form(
                    key: formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        section(sectionNames[0], Icons.badge_outlined, [
                          if (asset != null)
                            readOnlyField(
                              'Asset ID',
                              asset['asset_id']?.toString() ?? '',
                            ),
                          _field(
                            item,
                            'Asset Name',
                            hint: 'e.g. Passenger Lift',
                          ),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: DropdownButtonFormField<String>(
                              key: ValueKey(
                                'main-${selectedMainCategory ?? ''}',
                              ),
                              initialValue: selectedMainCategory,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Main Category',
                              ),
                              items: [
                                for (final name in availableMainCategories)
                                  DropdownMenuItem(
                                    value: name,
                                    child: Text(name),
                                  ),
                              ],
                              validator: (value) =>
                                  value == null || value.isEmpty
                                  ? 'Main Category is required.'
                                  : null,
                              onChanged: (value) {
                                setDialogState(() {
                                  selectedMainCategory = value;
                                  selectedSubcategory = null;
                                });
                              },
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: DropdownButtonFormField<String>(
                              key: ValueKey(
                                'subcategory-${selectedMainCategory ?? ''}-'
                                '${selectedSubcategory ?? ''}',
                              ),
                              initialValue: selectedSubcategory ?? '',
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Subcategory (Optional)',
                              ),
                              items: [
                                const DropdownMenuItem(
                                  value: '',
                                  child: Text('None'),
                                ),
                                for (final name in <String>{
                                  if (selectedMainCategory != null)
                                    ..._subcategoriesFor(selectedMainCategory!),
                                  if (selectedSubcategory != null)
                                    selectedSubcategory!,
                                })
                                  DropdownMenuItem(
                                    value: name,
                                    child: Text(name),
                                  ),
                              ],
                              onChanged: (value) {
                                setDialogState(() {
                                  selectedSubcategory =
                                      value == null || value.isEmpty
                                      ? null
                                      : value;
                                });
                              },
                            ),
                          ),
                          _field(
                            qty,
                            'Quantity',
                            keyboardType: TextInputType.number,
                            validator: (value) {
                              final number = int.tryParse(value?.trim() ?? '');
                              return number == null ||
                                      number < 1 ||
                                      number > 2147483647
                                  ? 'Enter a whole number of at least 1.'
                                  : null;
                            },
                          ),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: DropdownButtonFormField<String>(
                              initialValue: status,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Status',
                              ),
                              items: [
                                for (final value in _statuses)
                                  DropdownMenuItem(
                                    value: value,
                                    child: Text(value),
                                  ),
                              ],
                              onChanged: (value) {
                                if (value != null) {
                                  setDialogState(() => status = value);
                                }
                              },
                            ),
                          ),
                          optionalDropdown(
                            'Criticality',
                            criticality,
                            _criticalities,
                            (v) => criticality = v,
                          ),
                        ]),
                        section(sectionNames[1], Icons.settings_outlined, [
                          if (legacyBrand)
                            const Padding(
                              padding: EdgeInsets.only(bottom: 12),
                              child: Text(
                                'Existing combined value is shown below. '
                                'Separate the manufacturer and model if known.',
                                style: TextStyle(
                                  color: AppColors.grey,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          _field(
                            manufacturer,
                            'Manufacturer / Brand',
                            required: false,
                          ),
                          _field(model, 'Model Number', required: false),
                          _field(serial, 'Serial Number', required: false),
                          _field(
                            year,
                            'Year Manufactured',
                            required: false,
                            keyboardType: TextInputType.number,
                            hint: 'e.g. 2021',
                            validator: (value) {
                              final text = value?.trim() ?? '';
                              if (text.isEmpty) return null;
                              final number = int.tryParse(text);
                              return number == null ||
                                      number < 1 ||
                                      number > 9999
                                  ? 'Enter a valid year.'
                                  : null;
                            },
                          ),
                          _field(
                            power,
                            'Power Specifications',
                            required: false,
                            hint: 'e.g. 460V, 3-Phase',
                          ),
                          _field(
                            capacity,
                            'Capacity / Rating',
                            required: false,
                            hint: 'e.g. 15 Tons',
                          ),
                        ]),
                        section(sectionNames[2], Icons.location_on_outlined, [
                          readOnlyField('Property', propertyName),
                          if (legacyLocation)
                            const Padding(
                              padding: EdgeInsets.only(bottom: 12),
                              child: Text(
                                'Existing location is shown under Floor / Room / '
                                'Zone. You can separate the building and zone '
                                'if known.',
                                style: TextStyle(
                                  color: AppColors.grey,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          _field(
                            building,
                            'Building',
                            required: false,
                            hint: 'e.g. Block A',
                          ),
                          _field(
                            zone,
                            'Floor / Room / Zone',
                            required: false,
                            hint: 'e.g. Roof Zone 2',
                          ),
                          _field(team, 'Assigned Team', required: false),
                        ]),
                        section(sectionNames[3], Icons.build_outlined, [
                          _field(
                            hours,
                            'Initial Run Hours',
                            required: false,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            hint: 'e.g. 14250',
                            validator: (value) {
                              final text = value?.trim() ?? '';
                              if (text.isEmpty) return null;
                              final number = double.tryParse(text);
                              return number == null ||
                                      !number.isFinite ||
                                      number < 0
                                  ? 'Enter a non-negative number.'
                                  : null;
                            },
                          ),
                          optionalDropdown(
                            'PM Frequency',
                            pmFrequency,
                            _pmFrequencies,
                            (v) => pmFrequency = v,
                          ),
                          _field(
                            parts,
                            'Key Spare Parts',
                            required: false,
                            maxLines: 2,
                            hint: 'e.g. FILT-20x20, BELT-A42',
                          ),
                          _field(loto, 'LOTO Procedure ID', required: false),
                        ]),
                        section(sectionNames[4], Icons.description_outlined, [
                          _field(
                            remarks,
                            'Remarks',
                            required: false,
                            maxLines: 3,
                            hint: 'Additional information (optional)',
                          ),
                        ]),
                      ],
                    ),
                  ),
                ),
              ),
              actionsPadding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.red,
                    foregroundColor: AppColors.white,
                  ),
                  onPressed: () {
                    if (formKey.currentState!.validate()) {
                      Navigator.of(dialogContext).pop(true);
                    } else {
                      setDialogState(() => openSections.addAll(sectionNames));
                    }
                  },
                  child: Text(isEditing ? 'Save Changes' : 'Add Asset'),
                ),
              ],
            );
          },
        ),
      );
      if (saved != true ||
          !mounted ||
          _siteId != requestedSite ||
          _reportId != requestedReport ||
          _readOnly ||
          _saving) {
        return;
      }

      setState(() => _saving = true);
      try {
        final enteredManufacturer = _nullable(manufacturer.text);
        final enteredModel = _nullable(model.text);
        final enteredBuilding = _nullable(building.text);
        final enteredZone = _nullable(zone.text);
        final brandChanged =
            !isEditing ||
            enteredManufacturer != (legacyBrand ? oldBrand : oldManufacturer) ||
            enteredModel != oldModel;
        final locationChanged =
            !isEditing ||
            enteredBuilding != oldBuilding ||
            enteredZone != (legacyLocation ? oldLocation : oldZone);
        final newHours = double.tryParse(hours.text.trim());
        final previousHours = double.tryParse(
          asset?['initial_run_hours']?.toString() ?? '',
        );
        final hoursChanged = newHours != previousHours;

        // Retain the previous combined fields for current PDF/Smart Import
        // consumers. Unchanged legacy values are never guessed or split.
        final values = <String, dynamic>{
          'category': selectedMainCategory!,
          'subcategory': selectedSubcategory,
          'asset_item': item.text.trim(),
          'qty': int.parse(qty.text.trim()),
          'status': status,
          'criticality': criticality,
          if (brandChanged) ...{
            'manufacturer_brand': enteredManufacturer,
            'manufacturer': enteredManufacturer,
            'model_number': enteredModel,
            'brand_model': _joinAssetFields([
              enteredManufacturer,
              enteredModel,
            ], ' / '),
          },
          'serial_number': _nullable(serial.text),
          'year_manufactured': int.tryParse(year.text.trim()),
          'power_specs': _nullable(power.text),
          'capacity_rating': _nullable(capacity.text),
          if (locationChanged) ...{
            'building': enteredBuilding,
            'floor_room_zone': enteredZone,
            'location': _joinAssetFields([enteredBuilding, enteredZone], ' - '),
          },
          'assigned_team': _nullable(team.text),
          if (!isEditing || hoursChanged) ...{
            'initial_run_hours': newHours,
            'initial_meter_read_at': newHours == null
                ? null
                : DateTime.now().toUtc().toIso8601String(),
          },
          'pm_frequency': pmFrequency,
          'key_spare_parts': _nullable(parts.text),
          'loto_procedure_id': _nullable(loto.text),
          'remarks': _nullable(remarks.text),
        };
        String? generatedAssetId;
        if (asset != null) {
          await _supabase
              .from('asset_register')
              .update(values)
              .eq('id', asset['id'].toString())
              .eq('site_id', requestedSite)
              .select('id')
              .single();
        } else {
          final inserted = await _supabase
              .from('asset_register')
              .insert({...values, 'site_id': requestedSite})
              .select('asset_id')
              .single();
          generatedAssetId = inserted['asset_id']?.toString();
        }
        if (!mounted ||
            _siteId != requestedSite ||
            _reportId != requestedReport) {
          return;
        }
        await _loadAssets();
        if (!mounted ||
            _siteId != requestedSite ||
            _reportId != requestedReport) {
          return;
        }
        _message(
          isEditing
              ? 'Asset updated successfully.'
              : 'Asset added successfully: ${generatedAssetId ?? ""}',
        );
      } catch (e) {
        if (mounted &&
            _siteId == requestedSite &&
            _reportId == requestedReport) {
          _message('Could not save asset: $e', error: true);
        }
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    } finally {
      _disposeControllers(controllers);
    }
  }

  String? _joinAssetFields(List<String?> values, String separator) {
    final joined = values
        .whereType<String>()
        .where((v) => v.isNotEmpty)
        .join(separator);
    return joined.isEmpty ? null : joined;
  }

  // Keep renames/deletions transactional with the linked asset records.
  Future<void> _renameMainCategory(
    String id,
    String name,
    String prefix,
  ) async {
    await _supabase.rpc(
      'asset_category_admin_action',
      params: {
        'p_action': 'rename_main',
        'p_target_id': id,
        'p_new_name': name,
        'p_new_prefix': prefix,
      },
    );
  }

  Future<void> _renameSubcategory(
    String id,
    String name,
    String? prefix,
  ) async {
    await _supabase.rpc(
      'asset_category_admin_action',
      params: {
        'p_action': 'rename_sub',
        'p_target_id': id,
        'p_new_name': name,
        'p_new_prefix': prefix,
      },
    );
  }

  Future<void> _deleteMainCategory(String id) async {
    await _supabase.rpc(
      'asset_category_admin_action',
      params: {
        'p_action': 'delete_main',
        'p_target_id': id,
        'p_new_name': null,
      },
    );
  }

  Future<void> _deleteSubcategory(String id) async {
    await _supabase.rpc(
      'asset_category_admin_action',
      params: {'p_action': 'delete_sub', 'p_target_id': id, 'p_new_name': null},
    );
  }

  Future<void> _editCategories() async {
    if (_saving || _categoriesLoading || _openingCategories) return;

    final requestedSite = _siteId;
    final requestedReport = _reportId;
    setState(() => _openingCategories = true);

    try {
      // Refresh the real property-scoped permissions before opening the dialog.
      await _loadCategories();
      if (!mounted ||
          _siteId != requestedSite ||
          _reportId != requestedReport) {
        return;
      }
      if (_categoryError != null || !_canViewCategories) {
        _message(
          _categoryStatusMessage ?? 'Categories are unavailable.',
          error: true,
        );
        return;
      }

      // Check the selected report in Supabase instead of relying on a possibly
      // missing or stale status in the navigation payload.
      final currentReport = await _supabase
          .from('monthly_reports')
          .select('status')
          .eq('id', requestedReport)
          .eq('site_id', requestedSite)
          .maybeSingle();
      if (!mounted ||
          _siteId != requestedSite ||
          _reportId != requestedReport) {
        return;
      }
      if (currentReport == null) {
        _message(
          'The selected monthly report is unavailable or inaccessible.',
          error: true,
        );
        return;
      }
      final reportStatus = currentReport['status']
          ?.toString()
          .trim()
          .toLowerCase();
      if (reportStatus != 'draft') {
        _message(
          'This report is read-only. Open a draft report to edit categories.',
        );
        return;
      }

      await _showCategoryDialog();
    } catch (e) {
      if (mounted && _siteId == requestedSite && _reportId == requestedReport) {
        _message('Could not open Edit Categories: $e', error: true);
      }
    } finally {
      if (mounted) setState(() => _openingCategories = false);
    }
  }

  Future<void> _showCategoryDialog() async {
    if (_saving || !_canViewCategories || _categoriesLoading) return;
    if (_categoryError != null) {
      _message(
        _categoryStatusMessage ?? 'Could not load categories.',
        error: true,
      );
      return;
    }

    final mainName = TextEditingController();
    final subName = TextEditingController();
    final editName = TextEditingController();
    final mainPrefix = TextEditingController();
    final subPrefix = TextEditingController();
    final editPrefix = TextEditingController();
    String tab = 'main';
    String? parentId = _categories.isEmpty
        ? null
        : _categories.first['id']?.toString();
    String? editingId;
    String? deletingId;
    bool busy = false;
    String? dialogError;
    String? dialogSuccess;

    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final parents = _categories;
            if (parentId == null ||
                !parents.any((row) => row['id']?.toString() == parentId)) {
              parentId = parents.isEmpty
                  ? null
                  : parents.first['id']?.toString();
            }

            String parentName = '';
            String parentPrefix = '';
            for (final row in parents) {
              if (row['id']?.toString() == parentId) {
                parentName = row['name']?.toString() ?? '';
                parentPrefix = row['asset_id_prefix']?.toString() ?? '';
                break;
              }
            }

            final showingMain = tab == 'main';
            final rows = showingMain
                ? parents
                : _subcategories
                      .where(
                        (row) => row['category_id']?.toString() == parentId,
                      )
                      .toList();
            final newController = showingMain ? mainName : subName;
            final newPrefixController = showingMain ? mainPrefix : subPrefix;
            final newText = newController.text.trim();
            final newPrefix = newPrefixController.text.trim().toUpperCase();
            final validNewPrefix = _validAssetPrefix(
              newPrefix,
              isRequired: showingMain,
            );
            final alreadyExists = rows.any(
              (row) =>
                  (row['name']?.toString() ?? '').toLowerCase() ==
                  newText.toLowerCase(),
            );

            return AlertDialog(
              backgroundColor: AppColors.white,
              surfaceTintColor: Colors.transparent,
              title: const Text(
                'Edit Categories',
                style: TextStyle(
                  color: AppColors.black,
                  fontWeight: FontWeight.bold,
                ),
              ),
              content: SizedBox(
                width: 520,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                backgroundColor: showingMain
                                    ? AppColors.charcoal
                                    : AppColors.white,
                                foregroundColor: showingMain
                                    ? AppColors.white
                                    : AppColors.grey,
                                side: const BorderSide(color: AppColors.border),
                              ),
                              onPressed: busy
                                  ? null
                                  : () => setDialogState(() {
                                      tab = 'main';
                                      editingId = null;
                                      deletingId = null;
                                      dialogError = null;
                                      dialogSuccess = null;
                                    }),
                              child: const Text('Main Categories'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                backgroundColor: !showingMain
                                    ? AppColors.charcoal
                                    : AppColors.white,
                                foregroundColor: !showingMain
                                    ? AppColors.white
                                    : AppColors.grey,
                                side: const BorderSide(color: AppColors.border),
                              ),
                              onPressed: busy
                                  ? null
                                  : () => setDialogState(() {
                                      tab = 'sub';
                                      editingId = null;
                                      deletingId = null;
                                      dialogError = null;
                                      dialogSuccess = null;
                                    }),
                              child: const Text('Subcategories'),
                            ),
                          ),
                        ],
                      ),
                      if (!showingMain) ...[
                        const SizedBox(height: 16),
                        DropdownButtonFormField<String>(
                          key: ValueKey('parent-${parentId ?? ''}'),
                          initialValue: parentId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Main Category',
                          ),
                          items: [
                            for (final row in parents)
                              DropdownMenuItem<String>(
                                value: row['id'].toString(),
                                child: Text(row['name'].toString()),
                              ),
                          ],
                          onChanged: busy
                              ? null
                              : (value) => setDialogState(() {
                                  parentId = value;
                                  editingId = null;
                                  deletingId = null;
                                  dialogError = null;
                                  dialogSuccess = null;
                                }),
                        ),
                      ],
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              showingMain ? 'Main Categories' : 'Subcategories',
                              style: const TextStyle(
                                color: AppColors.black,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            '${rows.length} items',
                            style: const TextStyle(
                              color: AppColors.grey,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 300),
                        child: rows.isEmpty
                            ? const Padding(
                                padding: EdgeInsets.symmetric(vertical: 16),
                                child: Text(
                                  'No categories added yet.',
                                  style: TextStyle(color: AppColors.grey),
                                ),
                              )
                            : ListView(
                                shrinkWrap: true,
                                primary: false,
                                children: [
                                  for (final row in rows) ...[
                                    Builder(
                                      builder: (context) {
                                        final id = row['id'].toString();
                                        final name =
                                            row['name']?.toString() ?? '';
                                        final prefix =
                                            row['asset_id_prefix']
                                                ?.toString() ??
                                            '';
                                        final editedPrefix = editPrefix.text
                                            .trim()
                                            .toUpperCase();
                                        final validEditPrefix =
                                            _validAssetPrefix(
                                              editedPrefix,
                                              isRequired: showingMain,
                                            );
                                        final childCount = showingMain
                                            ? _subcategories
                                                  .where(
                                                    (s) =>
                                                        s['category_id']
                                                            ?.toString() ==
                                                        id,
                                                  )
                                                  .length
                                            : 0;
                                        final linkedCount = showingMain
                                            ? _assets
                                                  .where(
                                                    (asset) =>
                                                        _mainCategoryFor(
                                                          asset,
                                                        ) ==
                                                        name,
                                                  )
                                                  .length
                                            : _assets
                                                  .where(
                                                    (asset) =>
                                                        _mainCategoryFor(
                                                              asset,
                                                            ) ==
                                                            parentName &&
                                                        _subcategoryFor(
                                                              asset,
                                                            ) ==
                                                            name,
                                                  )
                                                  .length;
                                        final blocked =
                                            linkedCount > 0 ||
                                            (showingMain && childCount > 0);
                                        final duplicateEdit = rows.any(
                                          (other) =>
                                              other['id']?.toString() != id &&
                                              (other['name']?.toString() ?? '')
                                                      .toLowerCase() ==
                                                  editName.text
                                                      .trim()
                                                      .toLowerCase(),
                                        );
                                        final isEditing = editingId == id;
                                        final isDeleting = deletingId == id;

                                        return Container(
                                          margin: const EdgeInsets.only(
                                            bottom: 8,
                                          ),
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: AppColors.white,
                                            border: Border.all(
                                              color: AppColors.border,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        Text(
                                                          name,
                                                          style:
                                                              const TextStyle(
                                                                color: AppColors
                                                                    .black,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w500,
                                                              ),
                                                        ),
                                                        Text(
                                                          prefix.isNotEmpty
                                                              ? 'Prefix: $prefix'
                                                              : 'Prefix: $parentPrefix (inherited)',
                                                          style:
                                                              const TextStyle(
                                                                color: AppColors
                                                                    .grey,
                                                                fontSize: 11,
                                                              ),
                                                        ),
                                                        if (showingMain)
                                                          Text(
                                                            '$childCount subcategories',
                                                            style:
                                                                const TextStyle(
                                                                  color:
                                                                      AppColors
                                                                          .grey,
                                                                  fontSize: 11,
                                                                ),
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                                  if (_canEditCategories)
                                                    IconButton(
                                                      tooltip: 'Edit',
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                      icon: const Icon(
                                                        Icons.edit_outlined,
                                                        size: 19,
                                                      ),
                                                      onPressed: busy
                                                          ? null
                                                          : () => setDialogState(
                                                              () {
                                                                editingId =
                                                                    isEditing
                                                                    ? null
                                                                    : id;
                                                                deletingId =
                                                                    null;
                                                                editName.text =
                                                                    name;
                                                                editPrefix
                                                                        .text =
                                                                    prefix;
                                                                dialogError =
                                                                    null;
                                                                dialogSuccess =
                                                                    null;
                                                              },
                                                            ),
                                                    ),
                                                  if (_canDeleteCategories)
                                                    IconButton(
                                                      tooltip: 'Delete',
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                      color: AppColors.red,
                                                      icon: const Icon(
                                                        Icons.delete_outline,
                                                        size: 19,
                                                      ),
                                                      onPressed: busy
                                                          ? null
                                                          : () => setDialogState(
                                                              () {
                                                                deletingId =
                                                                    isDeleting
                                                                    ? null
                                                                    : id;
                                                                editingId =
                                                                    null;
                                                                dialogError =
                                                                    null;
                                                                dialogSuccess =
                                                                    null;
                                                              },
                                                            ),
                                                    ),
                                                ],
                                              ),
                                              if (isEditing &&
                                                  _canEditCategories) ...[
                                                const SizedBox(height: 10),
                                                TextField(
                                                  controller: editName,
                                                  onChanged: (_) =>
                                                      setDialogState(() {}),
                                                  decoration: InputDecoration(
                                                    labelText: showingMain
                                                        ? 'Main Category Name'
                                                        : 'Subcategory Name',
                                                  ),
                                                ),
                                                const SizedBox(height: 10),
                                                TextField(
                                                  controller: editPrefix,
                                                  enabled: !busy,
                                                  textCapitalization:
                                                      TextCapitalization
                                                          .characters,
                                                  onChanged: (_) =>
                                                      setDialogState(() {}),
                                                  decoration: InputDecoration(
                                                    labelText: showingMain
                                                        ? 'Asset ID Prefix'
                                                        : 'Asset ID Prefix (Optional)',
                                                    hintText: showingMain
                                                        ? 'e.g. AC'
                                                        : 'Inherit $parentPrefix when blank',
                                                    errorText: validEditPrefix
                                                        ? null
                                                        : 'Use 1 to 10 letters or numbers.',
                                                  ),
                                                ),
                                                if (duplicateEdit) ...[
                                                  const SizedBox(height: 6),
                                                  const Text(
                                                    'This name already exists.',
                                                    style: TextStyle(
                                                      color: AppColors.redDark,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ],
                                                const SizedBox(height: 8),
                                                Row(
                                                  mainAxisAlignment:
                                                      MainAxisAlignment.end,
                                                  children: [
                                                    TextButton(
                                                      onPressed: busy
                                                          ? null
                                                          : () => setDialogState(
                                                              () => editingId =
                                                                  null,
                                                            ),
                                                      child: const Text(
                                                        'Cancel',
                                                      ),
                                                    ),
                                                    FilledButton(
                                                      style:
                                                          FilledButton.styleFrom(
                                                            backgroundColor:
                                                                AppColors.red,
                                                          ),
                                                      onPressed:
                                                          busy ||
                                                              !_canEditCategories ||
                                                              editName.text
                                                                  .trim()
                                                                  .isEmpty ||
                                                              duplicateEdit ||
                                                              !validEditPrefix ||
                                                              (editName.text
                                                                          .trim() ==
                                                                      name &&
                                                                  editedPrefix ==
                                                                      prefix)
                                                          ? null
                                                          : () async {
                                                              final newName =
                                                                  editName.text
                                                                      .trim();
                                                              setDialogState(() {
                                                                busy = true;
                                                                dialogError =
                                                                    null;
                                                                dialogSuccess =
                                                                    null;
                                                              });
                                                              try {
                                                                if (showingMain) {
                                                                  await _renameMainCategory(
                                                                    id,
                                                                    newName,
                                                                    editedPrefix,
                                                                  );
                                                                  if (mounted &&
                                                                      _selectedCategory ==
                                                                          name) {
                                                                    setState(() {
                                                                      _selectedCategory =
                                                                          newName;
                                                                      if (_expandedCategory ==
                                                                          name) {
                                                                        _expandedCategory =
                                                                            newName;
                                                                      }
                                                                    });
                                                                  }
                                                                } else {
                                                                  await _renameSubcategory(
                                                                    id,
                                                                    newName,
                                                                    _nullable(
                                                                      editedPrefix,
                                                                    ),
                                                                  );
                                                                  if (mounted &&
                                                                      _selectedCategory ==
                                                                          parentName &&
                                                                      _selectedSubcategory ==
                                                                          name) {
                                                                    setState(
                                                                      () => _selectedSubcategory =
                                                                          newName,
                                                                    );
                                                                  }
                                                                }
                                                                await _loadCategories();
                                                                await _loadAssets();
                                                                if (!dialogContext
                                                                    .mounted) {
                                                                  return;
                                                                }
                                                                setDialogState(() {
                                                                  editingId =
                                                                      null;
                                                                  busy = false;
                                                                  dialogSuccess =
                                                                      'Category updated.';
                                                                });
                                                              } catch (e) {
                                                                if (!dialogContext
                                                                    .mounted) {
                                                                  return;
                                                                }
                                                                setDialogState(() {
                                                                  busy = false;
                                                                  dialogError =
                                                                      'Could not rename category: $e';
                                                                });
                                                              }
                                                            },
                                                      child: const Text('Save'),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                              if (isDeleting &&
                                                  _canDeleteCategories) ...[
                                                const SizedBox(height: 10),
                                                Container(
                                                  padding: const EdgeInsets.all(
                                                    10,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: AppColors.background,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          8,
                                                        ),
                                                  ),
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        'Delete "$name"?',
                                                        style: const TextStyle(
                                                          fontWeight:
                                                              FontWeight.w600,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 6),
                                                      Text(
                                                        blocked
                                                            ? showingMain &&
                                                                      childCount >
                                                                          0
                                                                  ? 'Remove its subcategories before deleting this main category.'
                                                                  : 'This category is used by existing assets. Reassign those assets before deleting it.'
                                                            : 'This unused category will be deleted.',
                                                        style: const TextStyle(
                                                          color: AppColors.grey,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 8),
                                                      Row(
                                                        mainAxisAlignment:
                                                            MainAxisAlignment
                                                                .end,
                                                        children: [
                                                          TextButton(
                                                            onPressed: busy
                                                                ? null
                                                                : () => setDialogState(
                                                                    () =>
                                                                        deletingId =
                                                                            null,
                                                                  ),
                                                            child: const Text(
                                                              'Cancel',
                                                            ),
                                                          ),
                                                          FilledButton(
                                                            style:
                                                                FilledButton.styleFrom(
                                                                  backgroundColor:
                                                                      AppColors
                                                                          .red,
                                                                ),
                                                            onPressed:
                                                                busy ||
                                                                    blocked ||
                                                                    !_canDeleteCategories
                                                                ? null
                                                                : () async {
                                                                    setDialogState(() {
                                                                      busy =
                                                                          true;
                                                                      dialogError =
                                                                          null;
                                                                      dialogSuccess =
                                                                          null;
                                                                    });
                                                                    try {
                                                                      if (showingMain) {
                                                                        await _deleteMainCategory(
                                                                          id,
                                                                        );
                                                                      } else {
                                                                        await _deleteSubcategory(
                                                                          id,
                                                                        );
                                                                      }
                                                                      await _loadCategories();
                                                                      if (!dialogContext
                                                                          .mounted) {
                                                                        return;
                                                                      }
                                                                      setDialogState(() {
                                                                        deletingId =
                                                                            null;
                                                                        busy =
                                                                            false;
                                                                        dialogSuccess =
                                                                            'Category deleted.';
                                                                      });
                                                                    } catch (
                                                                      e
                                                                    ) {
                                                                      if (!dialogContext
                                                                          .mounted) {
                                                                        return;
                                                                      }
                                                                      setDialogState(() {
                                                                        busy =
                                                                            false;
                                                                        dialogError =
                                                                            'Could not delete category: $e';
                                                                      });
                                                                    }
                                                                  },
                                                            child: const Text(
                                                              'Delete',
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                                  ],
                                ],
                              ),
                      ),
                      if (_canAddCategories) ...[
                        const Divider(height: 28),
                        _sectionLabel(
                          showingMain ? 'ADD MAIN CATEGORY' : 'ADD SUBCATEGORY',
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: newController,
                          enabled: !busy,
                          onChanged: (_) => setDialogState(() {}),
                          decoration: InputDecoration(
                            hintText: showingMain
                                ? 'Enter main category name'
                                : 'Enter subcategory name',
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: newPrefixController,
                          enabled: !busy,
                          textCapitalization: TextCapitalization.characters,
                          onChanged: (_) => setDialogState(() {}),
                          decoration: InputDecoration(
                            labelText: showingMain
                                ? 'Asset ID Prefix'
                                : 'Asset ID Prefix (Optional)',
                            hintText: showingMain
                                ? 'e.g. AC'
                                : 'Inherit $parentPrefix when blank',
                            errorText: newPrefix.isNotEmpty && !validNewPrefix
                                ? 'Use 1 to 10 letters or numbers.'
                                : null,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerRight,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.red,
                              foregroundColor: AppColors.white,
                            ),
                            onPressed:
                                busy ||
                                    !_canAddCategories ||
                                    newText.isEmpty ||
                                    alreadyExists ||
                                    !validNewPrefix ||
                                    (!showingMain && parentId == null)
                                ? null
                                : () async {
                                    setDialogState(() {
                                      busy = true;
                                      dialogError = null;
                                      dialogSuccess = null;
                                    });
                                    try {
                                      if (showingMain) {
                                        final inserted = await _supabase
                                            .from('asset_categories')
                                            .insert({
                                              'site_id': _siteId,
                                              'name': newText,
                                              'asset_id_prefix': newPrefix,
                                            })
                                            .select('id')
                                            .single();
                                        parentId = inserted['id']?.toString();
                                      } else {
                                        await _supabase
                                            .from('asset_subcategories')
                                            .insert({
                                              'category_id': parentId!,
                                              'name': newText,
                                              'asset_id_prefix': _nullable(
                                                newPrefix,
                                              ),
                                            });
                                      }
                                      await _loadCategories();
                                      if (!dialogContext.mounted) return;
                                      setDialogState(() {
                                        newController.clear();
                                        newPrefixController.clear();
                                        busy = false;
                                        dialogSuccess = showingMain
                                            ? 'Main category added.'
                                            : 'Subcategory added.';
                                      });
                                    } catch (e) {
                                      if (!dialogContext.mounted) return;
                                      setDialogState(() {
                                        busy = false;
                                        dialogError =
                                            'Could not add category: $e';
                                      });
                                    }
                                  },
                            icon: const Icon(Icons.add, size: 18),
                            label: const Text('Add'),
                          ),
                        ),
                        if (alreadyExists && newText.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          const Text(
                            'This category already exists.',
                            style: TextStyle(
                              color: AppColors.redDark,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                      if (dialogError != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          dialogError!,
                          style: const TextStyle(color: AppColors.redDark),
                        ),
                      ] else if (dialogSuccess != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          dialogSuccess!,
                          style: const TextStyle(color: Color(0xFF22683D)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              actionsPadding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
              actions: [
                TextButton(
                  onPressed: busy
                      ? null
                      : () => Navigator.of(dialogContext).pop(),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      mainName.dispose();
      subName.dispose();
      editName.dispose();
      mainPrefix.dispose();
      subPrefix.dispose();
      editPrefix.dispose();
    }
  }

  Future<void> _deleteAsset(Map<String, dynamic> asset) async {
    if (_readOnly || _saving) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.white,
        title: const Text('Delete Asset?'),
        content: Text(
          'Delete ${asset['asset_id']} — ${asset['asset_item']}?\n\n'
          'Deleting this asset also permanently deletes its linked '
          'service history and monthly condition records. '
          'Use Retire instead if you want to preserve the asset history. '
          'Remove any photo or video attachments before deleting.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted || _readOnly) return;
    final assetId = asset['id'].toString();
    if ((_mediaByAsset[assetId] ?? []).isNotEmpty) {
      _message(
        'Remove this asset’s photo/video attachments before deleting the asset.',
        error: true,
      );
      return;
    }

    setState(() => _saving = true);

    try {
      await _supabase
          .from('asset_register')
          .delete()
          .eq('id', asset['id'].toString())
          .eq('site_id', _siteId)
          .select('id')
          .single();

      await _loadAssets();

      if (!mounted) return;
      _message('Asset deleted successfully.');
    } catch (e) {
      if (!mounted) return;
      _message('Could not delete asset: $e', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _setRetired(Map<String, dynamic> asset, bool retired) async {
    if (_readOnly || _saving) return;

    setState(() => _saving = true);

    try {
      await _supabase
          .from('asset_register')
          .update({'status': retired ? 'Retired' : 'Active'})
          .eq('id', asset['id'].toString())
          .eq('site_id', _siteId)
          .select('id')
          .single();

      await _loadAssets();

      if (!mounted) return;
      _message(retired ? 'Asset retired.' : 'Asset reactivated.');
    } catch (e) {
      if (!mounted) return;
      _message('Could not update asset: $e', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _validAssetPrefix(String value, {required bool isRequired}) {
    final normalized = value.trim().toUpperCase();
    return normalized.isEmpty
        ? !isRequired
        : RegExp(r'^[A-Z0-9]{1,10}$').hasMatch(normalized);
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool required = true,
    TextInputType? keyboardType,
    String? Function(String?)? validator,
    String? hint,
    int maxLines = 1,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextFormField(
        controller: controller,
        keyboardType: keyboardType,
        maxLines: maxLines,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          alignLabelWithHint: maxLines > 1,
        ),
        validator:
            validator ??
            (value) {
              if (required && (value == null || value.trim().isEmpty)) {
                return '$label is required.';
              }
              return null;
            },
      ),
    );
  }

  Widget _expandArrow(
    bool expanded, {
    double size = 20,
    Color color = _uiMuted,
  }) {
    return AnimatedRotation(
      turns: expanded ? 0.5 : 0,
      duration: _uiDuration,
      curve: _uiCurve,
      child: Icon(Icons.keyboard_arrow_down, size: size, color: color),
    );
  }

  Widget _animatedReveal({required bool expanded, required Widget child}) {
    return ExcludeFocus(
      excluding: !expanded,
      child: ExcludeSemantics(
        excluding: !expanded,
        child: IgnorePointer(
          ignoring: !expanded,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(
              begin: expanded ? 1.0 : 0.0,
              end: expanded ? 1.0 : 0.0,
            ),
            duration: _uiDuration,
            curve: _uiCurve,
            child: child,
            builder: (context, factor, child) {
              return ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: factor,
                  child: child,
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Text(
      text,
      style: const TextStyle(
        color: AppColors.redDark,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.7,
      ),
    );
  }

  String? _nullable(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  void _disposeControllers(List<TextEditingController> controllers) {
    for (final controller in controllers) {
      controller.dispose();
    }
  }

  void _message(String message, {bool error = false}) {
    if (!mounted) return;

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: error ? AppColors.redDark : AppColors.charcoal,
        ),
      );
  }

  String _monthLabel() {
    final raw = widget.report['report_month'];

    if (raw == null) return 'Monthly report';

    final date = DateTime.tryParse(raw.toString());
    if (date == null) return 'Monthly report';

    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];

    return '${months[date.month - 1]} ${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.black,
        foregroundColor: AppColors.white,
        title: const Text('Asset Register'),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: AppColors.red),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading || _saving
                ? null
                : () {
                    _loadAssets();
                    _loadCategories();
                  },
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: _readOnly
          ? null
          : FloatingActionButton.extended(
              onPressed: _saving ? null : () => _editAsset(),
              backgroundColor: AppColors.red,
              foregroundColor: AppColors.white,
              icon: const Icon(Icons.add),
              label: const Text('Add Asset'),
            ),
      body: SafeArea(top: false, child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.red),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: AppColors.red, size: 44),
              const SizedBox(height: 12),
              const Text(
                'Unable to load the asset register.',
                style: TextStyle(
                  color: AppColors.black,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              SelectableText(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.grey),
              ),
              const SizedBox(height: 16),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppColors.red),
                onPressed: _loadAssets,
                child: const Text('Try Again'),
              ),
            ],
          ),
        ),
      );
    }

    final filteredAssets = _filteredAssets;
    return LayoutBuilder(
      builder: (context, constraints) {
        final inset = constraints.maxWidth < 600 ? 12.0 : 20.0;
        return ListView(
          padding: EdgeInsets.fromLTRB(inset, inset, inset, 100),
          children: [
            _buildHeader(),
            const SizedBox(height: 18),
            _buildSummary(),
            const SizedBox(height: 22),
            _buildFilters(),
            const SizedBox(height: 18),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Text.rich(
                  TextSpan(
                    text: 'Property Assets ',
                    style: const TextStyle(
                      color: _uiText,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                    children: [
                      TextSpan(
                        text: '${filteredAssets.length} of ${_assets.length}',
                        style: const TextStyle(
                          color: _uiMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.red,
                      ),
                      onPressed: filteredAssets.isEmpty
                          ? null
                          : () => setState(() {
                              _expandedAssets.addAll(
                                filteredAssets.map((a) => a['id'].toString()),
                              );
                            }),
                      child: const Text('Expand all'),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.red,
                      ),
                      onPressed: _expandedAssets.isEmpty
                          ? null
                          : () => setState(_expandedAssets.clear),
                      child: const Text('Collapse all'),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_assets.isEmpty)
              _buildEmptyState()
            else if (filteredAssets.isEmpty)
              _buildNoMatches()
            else
              _buildAssetTable(filteredAssets),
            if (_saving) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(color: AppColors.red),
            ],
          ],
        );
      },
    );
  }

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.charcoal,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'OPERATIONS',
            style: TextStyle(
              color: Color(0xFFF5A0A7),
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.3,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Asset Register',
            style: TextStyle(
              color: AppColors.white,
              fontSize: 24,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${_monthLabel()} • $_reportId',
            style: const TextStyle(
              color: Color(0xFFD1D5DB),
              fontSize: 12,
              height: 1.4,
            ),
          ),
          if (_readOnly) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: AppColors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lock_outline, color: AppColors.white, size: 16),
                  SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Completed report — editing disabled',
                      style: TextStyle(color: AppColors.white, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummary() {
    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          child: _summaryCard(
            'Total Assets',
            _assets.length,
            Icons.inventory_2_outlined,
            AppColors.red,
            onTap: () => _toggleStatus(null),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _summaryCard(
                'Active',
                _statusCount('Active'),
                Icons.check_circle_outline,
                const Color(0xFF22683D),
                onTap: () => _toggleStatus('Active'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _summaryCard(
                'Down',
                _statusCount('Down'),
                Icons.warning_amber_outlined,
                AppColors.red,
                onTap: () => _toggleStatus('Down'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _summaryCard(
                'Spare',
                _statusCount('Spare'),
                Icons.inventory_2_outlined,
                const Color(0xFF946200),
                onTap: () => _toggleStatus('Spare'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _summaryCard(
                'Retired',
                _statusCount('Retired'),
                Icons.block_outlined,
                AppColors.grey,
                onTap: () => _toggleStatus('Retired'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _summaryCard(
    String label,
    int count,
    IconData icon,
    Color accent, {
    VoidCallback? onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 104),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: accent, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      color: AppColors.grey,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '$count',
                    style: const TextStyle(
                      color: AppColors.black,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilters() {
    final hasFilters =
        _selectedCategory != null ||
        _selectedStatuses.isNotEmpty ||
        _searchController.text.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _searchController,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText:
                'Search asset, category, location, manufacturer or serial...',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _searchController.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    onPressed: () {
                      _searchController.clear();
                      setState(() {});
                    },
                    icon: const Icon(Icons.close),
                  ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 5,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text(
                    'Showing:',
                    style: TextStyle(color: AppColors.grey, fontSize: 12),
                  ),
                  if (_selectedStatuses.isEmpty)
                    const Text(
                      'All statuses',
                      style: TextStyle(color: AppColors.grey, fontSize: 12),
                    ),
                  for (final status in _statuses)
                    if (_selectedStatuses.contains(status))
                      Chip(
                        label: Text(status),
                        visualDensity: VisualDensity.compact,
                        onDeleted: () => _toggleStatus(status),
                      ),
                  if (hasFilters)
                    TextButton.icon(
                      onPressed: _clearFilters,
                      icon: const Icon(Icons.close, size: 16),
                      label: const Text('Clear filter'),
                    ),
                ],
              ),
            ),
            // Retain the existing category management entry point and checks.
            TextButton.icon(
              onPressed: _saving || _categoriesLoading || _openingCategories
                  ? null
                  : _editCategories,
              icon: const Icon(Icons.settings_outlined, size: 16),
              label: const Text('Edit Categories'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.red,
                textStyle: const TextStyle(fontWeight: FontWeight.normal),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _buildHierarchicalCategoryFilter(),
        if (_categoryStatusMessage != null) ...[
          const SizedBox(height: 6),
          Text(
            _categoryStatusMessage!,
            style: TextStyle(
              color:
                  _categoryError != null ||
                      (!_categoriesLoading && !_canViewCategories)
                  ? AppColors.red
                  : AppColors.grey,
              fontSize: 12,
            ),
          ),
          if (_categoryError != null)
            TextButton.icon(
              onPressed: _saving || _categoriesLoading ? null : _loadCategories,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Retry loading categories'),
            ),
        ],
      ],
    );
  }

  Widget _buildHierarchicalCategoryFilter() {
    final label = _selectedCategory == null
        ? 'All Categories'
        : _selectedSubcategory == null
        ? _selectedCategory!
        : '$_selectedCategory / $_selectedSubcategory';
    final enabled =
        !_categoriesLoading && _categoryError == null && _canViewCategories;
    final open = _categoryMenuOpen && enabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: enabled
                ? () => setState(() => _categoryMenuOpen = !_categoryMenuOpen)
                : null,
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: 'Filter by Main Category',
                enabled: enabled,
                border: const OutlineInputBorder(),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: enabled ? AppColors.black : AppColors.grey,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _expandArrow(open, size: 24, color: AppColors.grey),
                ],
              ),
            ),
          ),
        ),
        _animatedReveal(
          expanded: open,
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Container(
              constraints: const BoxConstraints(maxHeight: 320),
              decoration: BoxDecoration(
                color: AppColors.white,
                border: Border.all(color: AppColors.border),
                borderRadius: BorderRadius.circular(12),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListView(
                primary: false,
                shrinkWrap: true,
                padding: const EdgeInsets.all(5),
                children: [
                  _categoryOption(
                    'All Categories',
                    selected: _selectedCategory == null,
                    onTap: () => _chooseCategory(null),
                  ),
                  const Divider(height: 9, color: AppColors.border),
                  if (_mainCategories.isEmpty)
                    ListTile(
                      dense: true,
                      title: Text(
                        _categoryStatusMessage ?? 'No main categories.',
                        style: const TextStyle(color: AppColors.grey),
                      ),
                      onTap: _canAddCategories && !_readOnly && !_saving
                          ? () async {
                              setState(() => _categoryMenuOpen = false);
                              await _editCategories();
                            }
                          : null,
                    ),
                  for (final main in _mainCategories)
                    _buildCategoryBranch(main),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCategoryBranch(String main) {
    final subcategories = _subcategoriesFor(main);
    final expanded = _expandedCategory == main;
    final selected = _selectedCategory == main;

    return Padding(
      key: ValueKey('category-branch-$main'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _categoryOption(
            main,
            selected: selected,
            expanded: expanded,
            hasChildren: subcategories.isNotEmpty,
            onTap: () {
              if (subcategories.isEmpty) {
                _chooseCategory(main);
              } else {
                setState(() => _expandedCategory = expanded ? null : main);
              }
            },
          ),
          if (subcategories.isNotEmpty)
            _animatedReveal(
              expanded: expanded,
              child: Container(
                margin: const EdgeInsets.fromLTRB(15, 3, 3, 4),
                padding: const EdgeInsets.only(left: 8),
                decoration: const BoxDecoration(
                  border: Border(
                    left: BorderSide(color: AppColors.border, width: 2),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _categoryOption(
                      'All $main',
                      selected: selected && _selectedSubcategory == null,
                      onTap: () => _chooseCategory(main),
                      subcategory: true,
                    ),
                    for (final subcategory in subcategories)
                      _categoryOption(
                        subcategory,
                        selected:
                            selected && _selectedSubcategory == subcategory,
                        onTap: () => _chooseCategory(main, subcategory),
                        subcategory: true,
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _categoryOption(
    String title, {
    required bool selected,
    required VoidCallback onTap,
    bool expanded = false,
    bool hasChildren = false,
    bool subcategory = false,
  }) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: AnimatedContainer(
          duration: _uiDuration,
          curve: _uiCurve,
          padding: EdgeInsets.symmetric(
            horizontal: subcategory ? 10 : 12,
            vertical: subcategory ? 9 : 11,
          ),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.red.withValues(alpha: 0.10)
                : expanded
                ? AppColors.grey.withValues(alpha: 0.06)
                : AppColors.white,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: selected ? AppColors.red : AppColors.black,
                    fontWeight: selected || !subcategory
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
              ),
              if (hasChildren)
                _expandArrow(expanded, color: AppColors.grey)
              else if (selected)
                const Icon(Icons.check, color: AppColors.red, size: 18),
            ],
          ),
        ),
      ),
    );
  }

  String? _assetLocation(Map<String, dynamic> asset) {
    return _joinAssetFields([
          _display(asset['building']),
          _display(asset['floor_room_zone']),
        ], ' - ') ??
        _display(asset['location']);
  }

  String? _assetManufacturer(Map<String, dynamic> asset) {
    return _display(asset['manufacturer_brand']) ??
        _display(asset['manufacturer']) ??
        (_display(asset['model_number']) == null
            ? _display(asset['brand_model'])
            : null);
  }

  Widget _sortableHeading(
    String label,
    _AssetSortColumn column,
    int flex,
    bool compact, {
    bool center = false,
  }) {
    final active = _sortColumn == column;
    final color = active ? AppColors.redDark : _uiMuted;
    final icon = !active
        ? Icons.unfold_more
        : _sortAscending
        ? Icons.arrow_upward
        : Icons.arrow_downward;
    final nextAscending = !active || !_sortAscending;
    final direction = column == _AssetSortColumn.quantity
        ? (nextAscending ? 'lowest to highest' : 'highest to lowest')
        : (nextAscending ? 'A to Z' : 'Z to A');

    return Expanded(
      flex: flex,
      child: Tooltip(
        message: 'Sort $label: $direction',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(5),
            onTap: () => _sortBy(column),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 2 : 6,
                vertical: 5,
              ),
              child: Row(
                mainAxisAlignment: center
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: color,
                        fontSize: compact ? 10.5 : 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(icon, color: color, size: compact ? 12 : 15),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAssetTable(List<Map<String, dynamic>> assets) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 650;
        final nameFlex = compact ? 5 : 6;
        final chevronWidth = compact ? 20.0 : 30.0;
        final horizontalPadding = compact ? 5.0 : 14.0;

        Widget cell(
          String text,
          int flex, {
          bool header = false,
          bool strong = false,
          bool center = false,
          List<String> secondary = const [],
          Color? color,
        }) {
          return Expanded(
            flex: flex,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 2 : 6),
              child: Column(
                crossAxisAlignment: center
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    text,
                    maxLines: header ? 2 : 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: header
                          ? (compact ? 10.5 : 12)
                          : (compact ? 12 : 13),
                      fontWeight: header || strong
                          ? FontWeight.w600
                          : FontWeight.w400,
                      height: 1.3,
                      color: color ?? (header ? _uiMuted : _uiText),
                    ),
                  ),
                  for (final line in secondary)
                    if (line.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        line,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: _uiMuted,
                          height: 1.3,
                        ),
                      ),
                    ],
                ],
              ),
            ),
          );
        }

        Widget header() {
          return ColoredBox(
            color: _uiHeader,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPadding,
                vertical: 8,
              ),
              child: Row(
                children: [
                  _sortableHeading(
                    'Asset ID',
                    _AssetSortColumn.assetId,
                    3,
                    compact,
                  ),
                  _sortableHeading(
                    'Asset Name',
                    _AssetSortColumn.assetName,
                    nameFlex,
                    compact,
                  ),
                  _sortableHeading(
                    'Qty',
                    _AssetSortColumn.quantity,
                    2,
                    compact,
                    center: true,
                  ),
                  if (!compact) cell('Location', 4, header: true),
                  cell('Status', 3, header: true),
                  SizedBox(width: chevronWidth),
                ],
              ),
            ),
          );
        }

        Widget row(Map<String, dynamic> asset) {
          final id = asset['id'].toString();
          final expanded = _expandedAssets.contains(id);
          final status = asset['status']?.toString() ?? 'Active';
          final subcategory = _subcategoryFor(asset);
          final location = _assetLocation(asset);

          return Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => setState(() {
                if (!_expandedAssets.add(id)) _expandedAssets.remove(id);
              }),
              child: AnimatedContainer(
                duration: _uiDuration,
                curve: _uiCurve,
                color: expanded ? _uiSelected : AppColors.white,
                padding: EdgeInsets.symmetric(
                  horizontal: horizontalPadding,
                  vertical: 13,
                ),
                child: Row(
                  children: [
                    cell(
                      asset['asset_id']?.toString() ?? '—',
                      3,
                      strong: true,
                      color: AppColors.redDark,
                    ),
                    cell(
                      asset['asset_item']?.toString() ?? '—',
                      nameFlex,
                      strong: true,
                      secondary: [
                        ?subcategory,
                        if (compact && location != null) location,
                      ],
                    ),
                    cell('${asset['qty'] ?? 0}', 2, center: true),
                    if (!compact) cell(location ?? '—', 4),
                    Expanded(
                      flex: 3,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: _statusBadge(status),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: chevronWidth,
                      child: _expandArrow(expanded, size: compact ? 18 : 20),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Container(
          decoration: BoxDecoration(
            color: AppColors.white,
            border: Border.all(color: AppColors.border),
            borderRadius: BorderRadius.circular(10),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              header(),
              for (final asset in assets)
                Column(
                  key: ValueKey('asset-row-${asset['id']}'),
                  children: [
                    const Divider(height: 1, color: AppColors.border),
                    row(asset),
                    _AssetDetailsReveal(
                      expanded: _expandedAssets.contains(
                        asset['id'].toString(),
                      ),
                      builder: () => _buildExpandedAsset(asset),
                    ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildExpandedAsset(Map<String, dynamic> asset) {
    final retired = asset['status'] == 'Retired';

    Widget section(String title, Map<String, String?> fields) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel(title),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 900
                  ? 4
                  : constraints.maxWidth >= 560
                  ? 3
                  : constraints.maxWidth >= 280
                  ? 2
                  : 1;
              const gap = 14.0;
              final width = (constraints.maxWidth - (cols - 1) * gap) / cols;
              return Wrap(
                spacing: gap,
                runSpacing: 14,
                children: [
                  for (final entry in fields.entries)
                    SizedBox(
                      width: width,
                      child: _assetDetail(entry.key, entry.value ?? '—'),
                    ),
                ],
              );
            },
          ),
        ],
      );
    }

    final subcategory = _subcategoryFor(asset);
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _uiSurface,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            asset['asset_item']?.toString() ?? 'Asset',
            style: const TextStyle(
              color: _uiText,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '${asset['asset_id'] ?? ''} • ${_mainCategoryFor(asset)}'
            '${subcategory == null ? '' : ' • $subcategory'}',
            style: const TextStyle(color: _uiMuted, fontSize: 12, height: 1.4),
          ),
          const SizedBox(height: 16),
          section('Identification', {
            'QUANTITY': '${asset['qty'] ?? 0}',
            'STATUS': _display(asset['status']),
            'CRITICALITY': _display(asset['criticality']),
          }),
          const Divider(height: 28, color: AppColors.border),
          section('Equipment Specifications', {
            'MANUFACTURER / BRAND': _assetManufacturer(asset),
            'MODEL NUMBER': _display(asset['model_number']),
            'SERIAL NUMBER': _display(asset['serial_number']),
            'YEAR MANUFACTURED': _display(asset['year_manufactured']),
            'POWER SPECIFICATIONS': _display(asset['power_specs']),
            'CAPACITY / RATING': _display(asset['capacity_rating']),
          }),
          const Divider(height: 28, color: AppColors.border),
          section('Location & Ownership', {
            'PROPERTY': _propertyName,
            'BUILDING': _display(asset['building']),
            'FLOOR / ROOM / ZONE':
                _display(asset['floor_room_zone']) ??
                _display(asset['location']),
            'ASSIGNED TEAM': _display(asset['assigned_team']),
          }),
          const Divider(height: 28, color: AppColors.border),
          section('Maintenance & Parts', {
            'INITIAL RUN HOURS': _display(asset['initial_run_hours']),
            'PM FREQUENCY': _display(asset['pm_frequency']),
            'KEY SPARE PARTS': _display(asset['key_spare_parts']),
            'LOTO PROCEDURE ID': _display(asset['loto_procedure_id']),
          }),
          const Divider(height: 28, color: AppColors.border),
          _sectionLabel('Remarks'),
          const SizedBox(height: 9),
          Text(
            _display(asset['remarks']) ?? 'No remarks recorded.',
            style: const TextStyle(color: _uiText, fontSize: 13, height: 1.5),
          ),
          const Divider(height: 28, color: AppColors.border),
          _buildAssetMedia(asset),
          if (!_readOnly) ...[
            const Divider(height: 28, color: AppColors.border),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 6,
                runSpacing: 5,
                children: [
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.redDark,
                    ),
                    onPressed: _saving ? null : () => _editAsset(asset),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit'),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: _uiMuted),
                    onPressed: _saving
                        ? null
                        : () => _setRetired(asset, !retired),
                    icon: Icon(
                      retired
                          ? Icons.settings_backup_restore
                          : Icons.archive_outlined,
                      size: 18,
                    ),
                    label: Text(retired ? 'Reactivate' : 'Retire'),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.redDark,
                    ),
                    onPressed: _saving ? null : () => _deleteAsset(asset),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Delete'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _loadMedia(String site) async {
    if (!mounted || _siteId != site) return;
    setState(() {
      _mediaLoading = true;
      _mediaError = null;
    });
    try {
      final property = await _supabase
          .from('property_sites')
          .select('site_name')
          .eq('id', site)
          .maybeSingle();
      if (!mounted || _siteId != site) return;
      setState(() => _propertyName = _display(property?['site_name']));
      final records = await _supabase
          .from('asset_attachments')
          .select(
            'id,asset_uuid,storage_path,file_name,content_type,file_size_bytes,created_at,asset_register!inner(site_id)',
          )
          .eq('asset_register.site_id', site)
          .order('created_at', ascending: false);
      if (!mounted || _siteId != site) return;
      final grouped = <String, List<Map<String, dynamic>>>{};
      for (final row in records) {
        final item = Map<String, dynamic>.from(row);
        grouped.putIfAbsent(item['asset_uuid'].toString(), () => []).add(item);
      }
      setState(() {
        _mediaByAsset
          ..clear()
          ..addAll(grouped);
        _thumbnailUrls.clear();
      });
    } catch (e) {
      if (mounted && _siteId == site) {
        setState(() => _mediaError = 'Unable to load media: $e');
      }
    } finally {
      if (mounted && _siteId == site) setState(() => _mediaLoading = false);
    }
  }

  Future<String> _signedMediaUrl(String path) =>
      _supabase.storage.from(_mediaBucket).createSignedUrl(path, 300);

  Widget _buildAssetMedia(Map<String, dynamic> asset) {
    final media = _mediaByAsset[asset['id'].toString()] ?? [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: [
            _sectionLabel('Photo & Video'),
            if (!_readOnly)
              TextButton.icon(
                onPressed: _saving || _mediaLoading || _mediaError != null
                    ? null
                    : () => _uploadAssetMedia(asset),
                icon: const Icon(Icons.add_a_photo_outlined, size: 18),
                label: const Text('Add media'),
              ),
          ],
        ),
        if (_mediaLoading) const LinearProgressIndicator(),
        if (_mediaError != null) ...[
          Text(
            _mediaError!,
            style: const TextStyle(color: AppColors.red, fontSize: 12),
          ),
          TextButton(
            onPressed: _mediaLoading ? null : () => _loadMedia(_siteId),
            child: const Text('Retry'),
          ),
        ],
        if (!_mediaLoading && _mediaError == null && media.isEmpty)
          const Text(
            'No photos or videos attached.',
            style: TextStyle(color: AppColors.grey, fontSize: 12),
          ),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [for (final item in media) _mediaTile(item)],
        ),
      ],
    );
  }

  Widget _mediaTile(Map<String, dynamic> item) {
    final path = item['storage_path'].toString();
    final image = item['content_type'].toString().startsWith('image/');
    return SizedBox(
      width: 136,
      child: Card(
        clipBehavior: Clip.antiAlias,
        margin: EdgeInsets.zero,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: () => _openAssetMedia(item),
              child: SizedBox(
                width: 136,
                height: 86,
                child: image
                    ? FutureBuilder<String>(
                        future: _thumbnailUrls.putIfAbsent(
                          path,
                          () => _signedMediaUrl(path),
                        ),
                        builder: (context, snapshot) => snapshot.hasData
                            ? Image.network(
                                snapshot.data!,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => const Icon(
                                  Icons.image_not_supported_outlined,
                                ),
                              )
                            : snapshot.hasError
                            ? const Icon(Icons.image_not_supported_outlined)
                            : const Center(child: CircularProgressIndicator()),
                      )
                    : const Center(
                        child: Icon(
                          Icons.play_circle_outline,
                          size: 40,
                          color: AppColors.red,
                        ),
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(6),
              child: Text(
                item['file_name'].toString(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
            ),
            if (!_readOnly)
              TextButton.icon(
                onPressed: _saving ? null : () => _removeAssetMedia(item),
                icon: const Icon(Icons.delete_outline, size: 15),
                label: const Text('Remove', style: TextStyle(fontSize: 11)),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openAssetMedia(Map<String, dynamic> item) async {
    final site = _siteId;
    try {
      final url = await _signedMediaUrl(item['storage_path'].toString());
      if (!mounted || _siteId != site) return;
      if (item['content_type'].toString().startsWith('image/')) {
        await showDialog<void>(
          context: context,
          builder: (context) => Dialog(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900, maxHeight: 700),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    title: Text(item['file_name'].toString()),
                    trailing: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                  Flexible(
                    child: InteractiveViewer(
                      child: Image.network(
                        url,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('Image unavailable.'),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      } else if (!await launchUrl(
        Uri.parse(url),
        webOnlyWindowName: '_blank',
      )) {
        throw Exception('Could not open video.');
      }
    } catch (e) {
      if (mounted && _siteId == site) {
        _message('Could not open media: $e', error: true);
      }
    }
  }

  Future<void> _uploadAssetMedia(Map<String, dynamic> asset) async {
    if (_readOnly || _saving) return;
    final site = _siteId;
    final report = _reportId;
    final assetUuid = asset['id'].toString();
    setState(() => _saving = true);
    String? path;
    String? metadataId;
    bool uploaded = false;
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: _mediaTypes.keys.toList(),
      );
      if (file == null ||
          !mounted ||
          _siteId != site ||
          _reportId != report ||
          _readOnly) {
        return;
      }
      final ext = file.extension?.toLowerCase() ?? '';
      final mime = _mediaTypes[ext];
      final bytes = await file.readAsBytes();
      if (!mounted || _siteId != site || _reportId != report || _readOnly) {
        return;
      }
      final max = mime?.startsWith('image/') == true
          ? 5 * 1024 * 1024
          : 20 * 1024 * 1024;
      if (mime == null || bytes.isEmpty || bytes.length > max) {
        throw Exception(
          'Select a supported photo (up to 5 MB) or video (up to 20 MB).',
        );
      }
      final user = _supabase.auth.currentUser;
      if (user == null) throw Exception('Please sign in again.');
      final random = Random.secure();
      final nonce = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      path = '$site/$assetUuid/$nonce.$ext';
      final inserted = await _supabase
          .from('asset_attachments')
          .insert({
            'asset_uuid': assetUuid,
            'storage_path': path,
            'file_name': file.name,
            'content_type': mime,
            'file_size_bytes': bytes.length,
            'uploaded_by': user.id,
          })
          .select('id')
          .single();
      metadataId = inserted['id'].toString();
      await _supabase.storage
          .from(_mediaBucket)
          .uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: mime, upsert: false),
          );
      uploaded = true;
      if (mounted && _siteId == site) {
        await _loadMedia(site);
        if (mounted && _siteId == site) _message('Media uploaded.');
      }
    } catch (e) {
      // Remove an incomplete metadata row only after removing its object.
      if (!uploaded && metadataId != null && path != null) {
        try {
          await _supabase.storage.from(_mediaBucket).remove([path]);
          await _supabase
              .from('asset_attachments')
              .delete()
              .eq('id', metadataId);
        } catch (_) {
          /* Keep the row for retryable cleanup. */
        }
      }
      if (mounted && _siteId == site) {
        await _loadMedia(site);
        if (mounted && _siteId == site) {
          _message('Could not upload media: $e', error: true);
        }
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _removeAssetMedia(Map<String, dynamic> item) async {
    if (_readOnly || _saving) return;
    final site = _siteId;
    final report = _reportId;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove attachment?'),
        content: Text('Permanently remove ${item['file_name']}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        _siteId != site ||
        _reportId != report ||
        _readOnly ||
        _saving) {
      return;
    }
    setState(() => _saving = true);
    try {
      await _supabase.storage.from(_mediaBucket).remove([
        item['storage_path'].toString(),
      ]);
      await _supabase
          .from('asset_attachments')
          .delete()
          .eq('id', item['id'].toString())
          .select('id')
          .single();
      if (mounted && _siteId == site) {
        await _loadMedia(site);
        if (mounted && _siteId == site) _message('Attachment removed.');
      }
    } catch (e) {
      if (mounted && _siteId == site) {
        _message('Could not remove attachment: $e', error: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _statusBadge(String status) {
    final Color color;
    switch (status) {
      case 'Active':
        color = const Color(0xFF247445);
        break;
      case 'Down':
        color = AppColors.redDark;
        break;
      case 'Spare':
        color = const Color(0xFF946200);
        break;
      default:
        color = _uiMuted;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        status,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _assetDetail(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: _uiMuted,
            fontSize: 11,
            fontWeight: FontWeight.w500,
            height: 1.3,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          value,
          style: const TextStyle(
            color: _uiText,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState() {
    return _emptyPanel(
      icon: Icons.inventory_2_outlined,
      title: 'No assets registered yet',
      description: _readOnly
          ? 'This report is completed and the asset register is read-only.'
          : 'Register the first asset for this property using the Add Asset button.',
    );
  }

  Widget _buildNoMatches() {
    return _emptyPanel(
      icon: Icons.search_off_outlined,
      title: 'No matching assets',
      description:
          'Try another search term or change the status or category filter.',
      action: TextButton(
        onPressed: _clearFilters,
        child: const Text('Clear filters'),
      ),
    );
  }

  Widget _emptyPanel({
    required IconData icon,
    required String title,
    required String description,
    Widget? action,
  }) {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Icon(icon, size: 44, color: AppColors.red),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.black,
              fontSize: 17,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            description,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.grey, height: 1.5),
          ),
          if (action != null) ...[const SizedBox(height: 8), action],
        ],
      ),
    );
  }

  String? _display(dynamic value, {String? fallback}) {
    if (value == null || value.toString().trim().isEmpty) {
      return fallback;
    }

    return value.toString().trim();
  }
}

class _AssetDetailsReveal extends StatefulWidget {
  final bool expanded;
  final Widget Function() builder;

  const _AssetDetailsReveal({required this.expanded, required this.builder});

  @override
  State<_AssetDetailsReveal> createState() => _AssetDetailsRevealState();
}

class _AssetDetailsRevealState extends State<_AssetDetailsReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _size;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
      value: widget.expanded ? 1.0 : 0.0,
    );
    _size = _controller.drive(CurveTween(curve: Curves.easeInOutCubic));
    _controller.addStatusListener(_onStatusChanged);
  }

  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant _AssetDetailsReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded == oldWidget.expanded) return;
    if (widget.expanded) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.expanded && _controller.isDismissed) {
      return const SizedBox.shrink();
    }

    return ExcludeFocus(
      excluding: !widget.expanded,
      child: IgnorePointer(
        ignoring: !widget.expanded,
        child: AnimatedBuilder(
          animation: _size,
          child: widget.builder(),
          builder: (context, child) {
            return ClipRect(
              child: Align(
                alignment: Alignment.topCenter,
                heightFactor: _size.value,
                child: child,
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatusChanged);
    _controller.dispose();
    super.dispose();
  }
}
