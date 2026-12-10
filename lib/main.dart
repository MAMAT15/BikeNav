import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_polyline_algorithm/google_polyline_algorithm.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;

import 'api_client.dart';
import 'auth_gateway.dart';
import 'config.dart';
import 'screens/add_path.dart';
import 'screens/community_paths.dart';
import 'services/mta_realtime_service.dart';
import 'services/mta_subway_service.dart';
import 'services/path_service.dart';
import 'screens/route_preferences.dart';
import 'theme/app_theme.dart';
import 'services/distance_format.dart';
import 'services/mta_line_colors.dart';
import 'services/train_trip_summary.dart';
import 'services/trip_progress.dart';
import 'widgets/route_legend.dart';
import 'widgets/train_direction_tile.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: supabaseUrl,
    publishableKey: supabasePublishableKey,
  );

  // Remove the old on-phone accounts. They stored passwords as plain text.
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove('bike_nav_accounts');
  await prefs.remove('bike_nav_current_user');

  runApp(const BikeNavApp());
}

class BikeNavApp extends StatelessWidget {
  const BikeNavApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'BikeNav',
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.system,
      home: const AppStartGate(),
    );
  }
}

class AppStartGate extends StatefulWidget {
  const AppStartGate({super.key});

  @override
  State<AppStartGate> createState() => _AppStartGateState();
}

class _AppStartGateState extends State<AppStartGate> {
  late final Future<String?> _signedInUser = AuthService.getSignedInUser();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _signedInUser,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final email = snapshot.data;
        return email == null ? const AuthScreen() : MapScreen(userEmail: email);
      },
    );
  }
}

class BikeProfile {
  final int? id;
  final String name;
  final String type;
  final bool isElectric;
  final int? electricClass;
  final bool isActive;

  const BikeProfile({
    this.id,
    required this.name,
    required this.type,
    required this.isElectric,
    this.electricClass,
    this.isActive = false,
  });

  Map<String, dynamic> toMap() => {
    'name': name,
    'type': type,
    'isElectric': isElectric,
    'electricClass': electricClass,
  };

  factory BikeProfile.fromMap(Map<String, dynamic> map) {
    return BikeProfile(
      id: (map['id'] as num?)?.toInt(),
      name: map['name'] as String? ?? '',
      type: map['type'] as String? ?? '',
      isElectric: map['isElectric'] as bool? ?? false,
      electricClass: (map['electricClass'] as num?)?.toInt(),
      isActive: map['isActive'] as bool? ?? false,
    );
  }
}

class Account {
  final String fullName;
  final String email;
  final BikeProfile? bikeProfile;
  final List<BikeProfile> bikeProfiles;

  const Account({
    required this.fullName,
    required this.email,
    this.bikeProfile,
    this.bikeProfiles = const [],
  });
}

// Keeps the screens using simple account methods while auth is handled by Supabase.
class AuthService {
  static Future<String?> getSignedInUser() async => authGateway.currentEmail;

  static Future<void> signIn(String email, String password) =>
      authGateway.signIn(email, password);

  static Future<void> signUp(String fullName, String email, String password) =>
      authGateway.signUp(fullName, email, password);

  static Future<void> signOut() => authGateway.signOut();

  // Gets the signed-in rider and all their bike profiles from the backend.
  static Future<Account?> findAccount(String email) async {
    final signedIn = authGateway.currentEmail;
    if (signedIn == null || signedIn.toLowerCase() != email.toLowerCase()) {
      return null;
    }

    final me = await ApiClient.getJson('/account/me');

    final profilesData = me['bikeProfiles'];
    final bikeProfiles = profilesData is List
        ? profilesData
              .whereType<Map>()
              .map(
                (profile) =>
                    BikeProfile.fromMap(Map<String, dynamic>.from(profile)),
              )
              .toList()
        : <BikeProfile>[];

    final bike = me['bikeProfile'];
    BikeProfile? activeBike;

    if (bike is Map) {
      activeBike = BikeProfile.fromMap(Map<String, dynamic>.from(bike));
    } else {
      for (final profile in bikeProfiles) {
        if (profile.isActive) {
          activeBike = profile;
          break;
        }
      }
    }

    return Account(
      fullName: me['fullName'] as String? ?? authGateway.fullName ?? '',
      email: signedIn,
      bikeProfile: activeBike,
      bikeProfiles: bikeProfiles,
    );
  }

  // Adds a new bike profile.
  static Future<void> addBikeProfile(BikeProfile bikeProfile) async {
    await ApiClient.sendJson(
      'POST',
      '/account/bike-profiles',
      bikeProfile.toMap(),
    );
  }

  // Updates an existing bike profile.
  static Future<void> updateBikeProfile(BikeProfile bikeProfile) async {
    final id = bikeProfile.id;
    if (id == null) {
      throw ArgumentError('Bike profile ID is required.');
    }

    await ApiClient.sendJson(
      'PUT',
      '/account/bike-profiles/$id',
      bikeProfile.toMap(),
    );
  }

  // Deletes a bike profile.
  static Future<void> deleteBikeProfile(int bikeProfileId) async {
    await ApiClient.sendJson(
      'DELETE',
      '/account/bike-profiles/$bikeProfileId',
      {},
    );
  }

  // Sets a bike profile as the active bike.
  static Future<void> setActiveBikeProfile(int bikeProfileId) async {
    await ApiClient.sendJson(
      'PUT',
      '/account/bike-profiles/$bikeProfileId/active',
      {},
    );
  }
}

class BikeProfileScreen extends StatelessWidget {
  final String userEmail;

  const BikeProfileScreen({super.key, required this.userEmail});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Bike profile')),
      body: FutureBuilder<Account?>(
        future: AuthService.findAccount(userEmail),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Text('Could not load bike profile: ${snapshot.error}'),
            );
          }
          final account = snapshot.data;
          if (account == null) {
            return const Center(child: Text('Could not find this account.'));
          }
          return _BikeProfileForm(account: account);
        },
      ),
    );
  }
}

class _BikeProfileForm extends StatefulWidget {
  final Account account;

  const _BikeProfileForm({required this.account});

  @override
  State<_BikeProfileForm> createState() => _BikeProfileFormState();
}

class _BikeProfileFormState extends State<_BikeProfileForm> {
  List<BikeProfile> _bikeProfiles = [];
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _bikeProfiles = List.from(widget.account.bikeProfiles);

    // Support accounts that only have the old single-bike field.
    if (_bikeProfiles.isEmpty && widget.account.bikeProfile != null) {
      _bikeProfiles.add(widget.account.bikeProfile!);
    }
  }

  Future<void> _reloadProfiles() async {
    final account = await AuthService.findAccount(widget.account.email);
    if (!mounted || account == null) return;

    setState(() {
      _bikeProfiles = account.bikeProfiles;
    });
  }

  Future<void> _editBikeProfile({BikeProfile? profile}) async {
    if (profile == null && _bikeProfiles.length >= 5) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You can save up to 5 bikes.')),
      );
      return;
    }

    final result = await showDialog<BikeProfile>(
      context: context,
      builder: (context) => _BikeProfileEditDialog(profile: profile),
    );

    if (result == null) return;

    setState(() => _isLoading = true);

    try {
      if (profile == null) {
        await AuthService.addBikeProfile(result);
      } else {
        await AuthService.updateBikeProfile(result);
      }

      await _reloadProfiles();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            profile == null ? 'Bike profile added.' : 'Bike profile updated.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not save bike profile: $error')),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _deleteBikeProfile(BikeProfile profile) async {
    final id = profile.id;
    if (id == null) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete bike?'),
        content: Text('Delete "${profile.name}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => _isLoading = true);

    try {
      await AuthService.deleteBikeProfile(id);
      await _reloadProfiles();

      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Bike profile deleted.')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete bike profile: $error')),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _setActiveBike(BikeProfile profile) async {
    final id = profile.id;
    if (id == null || profile.isActive) return;

    setState(() => _isLoading = true);

    try {
      await AuthService.setActiveBikeProfile(id);
      await _reloadProfiles();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${profile.name} is now your active bike.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not change active bike: $error')),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              'My Bikes (${_bikeProfiles.length}/5)',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            const Text('Choose which bike you currently use.'),
            const SizedBox(height: 16),

            if (_bikeProfiles.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text('You have not added a bike yet.'),
              ),

            ..._bikeProfiles.map((profile) {
              return Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 24,
                            backgroundColor: profile.isActive
                                ? AppColors.blue
                                : AppColors.blueTint,
                            child: Icon(
                              Icons.pedal_bike,
                              color: profile.isActive
                                  ? Colors.white
                                  : AppColors.blue,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  profile.name,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium,
                                ),
                                Text(
                                  '${profile.type}'
                                  '${profile.isElectric ? ' - E-bike Class ${profile.electricClass}' : ''}',
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (profile.isActive)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Chip(
                              avatar: Icon(
                                Icons.check_circle,
                                size: 18,
                                color: AppColors.green,
                              ),
                              label: Text('Active'),
                            ),
                          ),
                        ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          if (!profile.isActive)
                            TextButton.icon(
                              onPressed: _isLoading
                                  ? null
                                  : () => _setActiveBike(profile),
                              icon: const Icon(Icons.check_circle_outline),
                              label: const Text('Use this bike'),
                            ),
                          TextButton.icon(
                            onPressed: _isLoading
                                ? null
                                : () => _editBikeProfile(profile: profile),
                            icon: const Icon(Icons.edit_outlined),
                            label: const Text('Edit'),
                          ),
                          TextButton.icon(
                            onPressed: _isLoading
                                ? null
                                : () => _deleteBikeProfile(profile),
                            icon: const Icon(Icons.delete_outline),
                            label: const Text('Delete'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }),

            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _isLoading || _bikeProfiles.length >= 5
                  ? null
                  : () => _editBikeProfile(),
              icon: const Icon(Icons.add),
              label: const Text('Add bike'),
            ),
          ],
        ),

        if (_isLoading)
          const Positioned.fill(
            child: ColoredBox(
              color: Color(0x33000000),
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
      ],
    );
  }
}

class _BikeProfileEditDialog extends StatefulWidget {
  final BikeProfile? profile;

  const _BikeProfileEditDialog({this.profile});

  @override
  State<_BikeProfileEditDialog> createState() => _BikeProfileEditDialogState();
}

class _BikeProfileEditDialogState extends State<_BikeProfileEditDialog> {
  static const List<String> _bikeTypes = [
    'City / commuter',
    'Folding',
    'Cargo / utility',
    'Hybrid',
    'Road',
    'Other',
  ];

  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  String? _selectedType;
  bool _isElectric = false;
  int? _electricClass;

  @override
  void initState() {
    super.initState();

    final profile = widget.profile;
    _nameController = TextEditingController(text: profile?.name ?? '');
    _selectedType = profile?.type;
    _isElectric = profile?.isElectric ?? false;
    _electricClass = profile?.electricClass;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;

    Navigator.pop(
      context,
      BikeProfile(
        id: widget.profile?.id,
        name: _nameController.text.trim(),
        type: _selectedType!,
        isElectric: _isElectric,
        electricClass: _isElectric ? _electricClass : null,
        isActive: widget.profile?.isActive ?? false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.profile == null ? 'Add bike' : 'Edit bike'),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _nameController,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Bike name',
                  hintText: 'For example, City bike',
                ),
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'Enter a bike name.'
                    : null,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _selectedType,
                decoration: const InputDecoration(labelText: 'Bike type'),
                items:
                    [
                          ..._bikeTypes,
                          if (_selectedType != null &&
                              !_bikeTypes.contains(_selectedType))
                            _selectedType!,
                        ]
                        .map(
                          (type) =>
                              DropdownMenuItem(value: type, child: Text(type)),
                        )
                        .toList(),
                onChanged: (type) => setState(() => _selectedType = type),
                validator: (type) =>
                    type == null ? 'Choose a bike type.' : null,
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('This is an e-bike'),
                value: _isElectric,
                onChanged: (value) {
                  setState(() {
                    _isElectric = value;
                    if (!value) _electricClass = null;
                  });
                },
              ),
              if (_isElectric)
                DropdownButtonFormField<int>(
                  isExpanded: true,
                  initialValue: _electricClass,
                  decoration: const InputDecoration(labelText: 'E-bike class'),
                  items: [1, 2, 3]
                      .map(
                        (bikeClass) => DropdownMenuItem(
                          value: bikeClass,
                          child: Text('Class $bikeClass'),
                        ),
                      )
                      .toList(),
                  onChanged: (bikeClass) =>
                      setState(() => _electricClass = bikeClass),
                  validator: (bikeClass) =>
                      bikeClass == null ? 'Choose an e-bike class.' : null,
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _loginFormKey = GlobalKey<FormState>();
  final _signupFormKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _loginEmailController = TextEditingController();
  final _loginPasswordController = TextEditingController();
  final _signupEmailController = TextEditingController();
  final _signupPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _showLogin = true;
  bool _loginPasswordVisible = false;
  bool _signupPasswordVisible = false;
  bool _confirmPasswordVisible = false;

  @override
  void dispose() {
    _nameController.dispose();
    _loginEmailController.dispose();
    _loginPasswordController.dispose();
    _signupEmailController.dispose();
    _signupPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  // Supabase remembers the session, so there is nothing to save here.
  Future<void> _goToMap(String email) async {
    if (!mounted) return;
    // Supabase stores emails in lowercase; use its copy when there is one.
    final signedIn = authGateway.currentEmail ?? email;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => MapScreen(userEmail: signedIn)),
    );
  }

  // Sends the login details to AuthService, then opens the map.
  Future<void> _handleLogin() async {
    if (!_loginFormKey.currentState!.validate()) return;

    final messenger = ScaffoldMessenger.maybeOf(context);
    final email = _loginEmailController.text.trim();
    final password = _loginPasswordController.text;

    try {
      await AuthService.signIn(email, password);
    } on AuthFailure catch (error) {
      if (!mounted) return;
      messenger?.showSnackBar(SnackBar(content: Text(error.message)));
      return;
    }

    if (!mounted) return;
    await _goToMap(email);
  }

  // Checks the two passwords, creates the account, and opens the map.
  Future<void> _handleSignup() async {
    if (!_signupFormKey.currentState!.validate()) return;

    final messenger = ScaffoldMessenger.maybeOf(context);
    final name = _nameController.text.trim();
    final email = _signupEmailController.text.trim();
    final password = _signupPasswordController.text;
    final confirm = _confirmPasswordController.text;

    if (password != confirm) {
      if (!mounted) return;
      messenger?.showSnackBar(
        const SnackBar(content: Text('Passwords do not match.')),
      );
      return;
    }

    try {
      await AuthService.signUp(name, email, password);
    } on AuthFailure catch (error) {
      if (!mounted) return;
      messenger?.showSnackBar(SnackBar(content: Text(error.message)));
      return;
    }

    if (!mounted) return;
    await _goToMap(email);
  }

  // Shared email check used by both the login and sign-up forms.
  String? _validateEmail(String? value) {
    if (value == null || value.trim().isEmpty) return 'Enter your email';
    if (!value.contains('@')) return 'Enter a valid email';
    return null;
  }

  // Reusable email input for the login and sign-up forms.
  Widget _emailField(TextEditingController controller) {
    return TextFormField(
      controller: controller,
      keyboardType: TextInputType.emailAddress,
      decoration: const InputDecoration(
        labelText: 'Email',
        prefixIcon: Icon(Icons.email_outlined),
      ),
      validator: _validateEmail,
    );
  }

  // Reusable password input, including the show/hide button.
  Widget _passwordField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    required bool visible,
    required VoidCallback onToggleVisibility,
    required String? Function(String?) validator,
  }) {
    return TextFormField(
      controller: controller,
      obscureText: !visible,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon),
        suffixIcon: IconButton(
          onPressed: onToggleVisibility,
          icon: Icon(
            visible ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          ),
        ),
      ),
      validator: validator,
    );
  }

  // Keeps the main auth buttons looking the same on both forms.
  Widget _submitButton(String label, VoidCallback onPressed) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: FilledButton(onPressed: onPressed, child: Text(label)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 96,
                    height: 96,
                    decoration: const BoxDecoration(
                      color: AppColors.blueTint,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.directions_bike,
                      size: 52,
                      color: AppColors.blue,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    _showLogin ? 'Welcome back' : 'Create account',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineMedium
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _showLogin
                        ? 'Sign in to continue'
                        : 'Set up your BikeNav profile',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge
                        ?.copyWith(color: AppColors.muted),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: true, label: Text('Sign in')),
                        ButtonSegment(
                          value: false,
                          label: Text('Create account'),
                        ),
                      ],
                      selected: {_showLogin},
                      onSelectionChanged: (value) =>
                          setState(() => _showLogin = value.first),
                    ),
                  ),
                  const SizedBox(height: 24),
                  if (_showLogin) _buildLoginForm() else _buildSignupForm(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoginForm() {
    return Form(
      key: _loginFormKey,
      child: Column(
        children: [
          _emailField(_loginEmailController),
          const SizedBox(height: 16),
          _passwordField(
            controller: _loginPasswordController,
            label: 'Password',
            icon: Icons.lock_outline,
            visible: _loginPasswordVisible,
            onToggleVisibility: () =>
                setState(() => _loginPasswordVisible = !_loginPasswordVisible),
            validator: (value) =>
                value == null || value.isEmpty ? 'Enter your password' : null,
          ),
          const SizedBox(height: 24),
          _submitButton('Sign in', _handleLogin),
        ],
      ),
    );
  }

  Widget _buildSignupForm() {
    return Form(
      key: _signupFormKey,
      child: Column(
        children: [
          TextFormField(
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: 'Full name',
              prefixIcon: Icon(Icons.person_outline),
            ),
            validator: (value) => value == null || value.trim().isEmpty
                ? 'Enter your name'
                : null,
          ),
          const SizedBox(height: 16),
          _emailField(_signupEmailController),
          const SizedBox(height: 16),
          _passwordField(
            controller: _signupPasswordController,
            label: 'Password',
            icon: Icons.lock_outline,
            visible: _signupPasswordVisible,
            onToggleVisibility: () => setState(
              () => _signupPasswordVisible = !_signupPasswordVisible,
            ),
            validator: (value) {
              if (value == null || value.isEmpty) return 'Enter your password';
              if (value.length < 6) return 'Use at least 6 characters';
              return null;
            },
          ),
          const SizedBox(height: 16),
          _passwordField(
            controller: _confirmPasswordController,
            label: 'Confirm password',
            icon: Icons.lock_reset_outlined,
            visible: _confirmPasswordVisible,
            onToggleVisibility: () => setState(
              () => _confirmPasswordVisible = !_confirmPasswordVisible,
            ),
            validator: (value) =>
                value == null || value.isEmpty ? 'Confirm your password' : null,
          ),
          const SizedBox(height: 24),
          _submitButton('Create account', _handleSignup),
        ],
      ),
    );
  }
}

class MapScreen extends StatefulWidget {
  final String userEmail;

  const MapScreen({super.key, required this.userEmail});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

// Holds the map, route search, and active navigation state.
class _MapScreenState extends State<MapScreen> {
  final MapController _mapController = MapController();
  final TextEditingController _originController = TextEditingController(
    text: 'Current location',
  );
  final TextEditingController _destinationController = TextEditingController();
  Timer? _originSearchTimer;
  Timer? _destinationSearchTimer;
  int _originSearchVersion = 0;
  int _destinationSearchVersion = 0;
  List<PlaceSuggestion> _originSuggestions = const [];
  List<PlaceSuggestion> _destinationSuggestions = const [];
  PlaceSuggestion? _selectedOrigin;
  PlaceSuggestion? _selectedDestination;
  List<MtaStation> _trainRouteStations = const [];
  MtaSubwayData? _mtaSubwayData;
  LatLng? _currentLocation;
  LatLng? _routeStart;
  LatLng? _routeEnd;
  List<LatLng> _routePoints = const [];
  List<List<LatLng>> _routeSegments = const [];
  List<List<LatLng>> _fullRouteSegments = const [];
  List<MtaTrainLeg> _trainRouteLegs = const [];
  List<RouteInstruction> _directions = const [];
  StreamSubscription<Position>? _positionSubscription;
  Timer? _routeTrimTimer;
  double _routeProgressMeters = 0;
  int _nextDirectionIndex = 0;
  String _routeSummary = 'Search for a destination to plan your ride.';
  String _navigationMessage = '';
  bool _isLoading = false;
  bool _isLoadingMta = false;
  bool _isNavigating = false;
  bool _isRecalculating = false;
  bool _showNavigationPanel = false;
  bool _avoidFerries = false;
  bool _avoidBusyRoads = false;
  bool _avoidHills = false;
  bool _shortest = false;
  BikeProfile? _bikeProfile;
  bool _includeTrains = false;
  bool _routeUsesTrain = false;
  bool _showAllDirections = false;
  bool _editingSearch = false;
  bool _navPanelExpanded = false;
  double _routeDistanceMeters = 0;
  double _routeDurationSeconds = 0;
  DateTime? _routeArrival;
  double _heading = 0;
  DateTime? _lastRecalculation;
  List<CommunityPath> _communityPaths = const [];

  @override
  // Load the rider's saved profile and community paths when the map opens.
  void initState() {
    super.initState();
    _loadCommunityPaths();
    _loadBikeProfile();
  }

  // Loads saved paths so verified ones can be considered during route planning.
  Future<void> _loadCommunityPaths() async {
    try {
      final paths = await PathService.loadPaths();
      if (!mounted) return;
      setState(() => _communityPaths = paths);
    } catch (_) {
      // The map still works without the community path overlay.
    }
  }

  // Loads the current rider's bike settings for route preferences.
  Future<void> _loadBikeProfile() async {
    try {
      final account = await AuthService.findAccount(widget.userEmail);
      if (!mounted) return;
      setState(() => _bikeProfile = account?.bikeProfile);
    } catch (_) {
      // Routing falls back to a standard city bike without a profile.
    }
  }

  // The rider's bike and route choices, sent with every routing request.
  RoutePreferences get _routePreferences => RoutePreferences.forBike(
    bikeType: _bikeProfile?.type,
    isElectric: _bikeProfile?.isElectric ?? false,
    electricClass: _bikeProfile?.electricClass,
    avoidBusyRoads: _avoidBusyRoads,
    avoidHills: _avoidHills,
    shortest: _shortest,
  );

  // A route option chip. Changing it re-plans the trip, like Avoid ferries.
  int get _activeFilterCount => [
    _avoidFerries,
    _includeTrains,
    _avoidBusyRoads,
    _avoidHills,
    _shortest,
  ].where((on) => on).length;

  String get _activeFilterSummary => [
    if (_avoidFerries) 'No ferries',
    if (_includeTrains) 'Trains',
    if (_avoidBusyRoads) 'Quiet roads',
    if (_avoidHills) 'Flat',
    if (_shortest) 'Shortest',
  ].join(' · ');

  // Lets the rider change several filters, then re-plans once on Apply.
  Future<void> _showFiltersSheet() async {
    var ferries = _avoidFerries;
    var trains = _includeTrains;
    var busy = _avoidBusyRoads;
    var hills = _avoidHills;
    var shortest = _shortest;
    final bike = _bikeProfile;

    final apply = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) {
          Widget option({
            required IconData icon,
            required String title,
            required bool value,
            required ValueChanged<bool> onChanged,
            String? subtitle,
          }) {
            return SwitchListTile(
              secondary: Icon(icon),
              title: Text(title),
              subtitle: subtitle == null ? null : Text(subtitle),
              value: value,
              onChanged: (v) => setSheetState(() => onChanged(v)),
            );
          }

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Text(
                      'Route filters',
                      style: Theme.of(context).textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      bike == null
                          ? 'No bike profile yet: routing for a '
                                'standard city bike.'
                          : 'Routing for ${bike.name}'
                                ' (${bike.type}'
                                '${bike.isElectric ? ', e-bike' : ''})',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
                  option(
                    icon: Icons.directions_boat,
                    title: 'Avoid ferries',
                    value: ferries,
                    onChanged: (v) => ferries = v,
                  ),
                  option(
                    icon: Icons.train,
                    title: 'Include trains',
                    subtitle: trains
                        ? 'Uses MTA route data with estimated train times '
                              'and live arrival checks.'
                        : null,
                    value: trains,
                    onChanged: (v) => trains = v,
                  ),
                  option(
                    icon: Icons.traffic,
                    title: 'Avoid busy roads',
                    value: busy,
                    onChanged: (v) => busy = v,
                  ),
                  option(
                    icon: Icons.landscape,
                    title: 'Avoid hills',
                    value: hills,
                    onChanged: (v) => hills = v,
                  ),
                  option(
                    icon: Icons.straighten,
                    title: 'Shortest',
                    subtitle: shortest
                        ? 'Shortest ignores busy-road and hill preferences, '
                              'and may not avoid ferries.'
                        : null,
                    value: shortest,
                    onChanged: (v) => shortest = v,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Row(
                      children: [
                        TextButton(
                          onPressed: () => setSheetState(() {
                            ferries = false;
                            trains = false;
                            busy = false;
                            hills = false;
                            shortest = false;
                          }),
                          child: const Text('Reset'),
                        ),
                        const Spacer(),
                        FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: const Text('Apply'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (apply != true || !mounted) return;

    final trainsChanged = trains != _includeTrains;
    final changed =
        trainsChanged ||
        ferries != _avoidFerries ||
        busy != _avoidBusyRoads ||
        hills != _avoidHills ||
        shortest != _shortest;

    setState(() {
      _avoidFerries = ferries;
      _includeTrains = trains;
      _avoidBusyRoads = busy;
      _avoidHills = hills;
      _shortest = shortest;
      if (trainsChanged) {
        _clearPlannedRoute();
      }
    });

    if (changed && _destinationController.text.trim().isNotEmpty) {
      _planRoute();
    }
  }

  @override
  void dispose() {
    unawaited(_positionSubscription?.cancel());
    _routeTrimTimer?.cancel();
    _originSearchTimer?.cancel();
    _destinationSearchTimer?.cancel();
    _originController.dispose();
    _destinationController.dispose();
    super.dispose();
  }

  // Gets a GPS position after checking location services and permission.
  Future<LatLng> _getCurrentLocation() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw Exception('Turn on location services and try again.');
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission != LocationPermission.whileInUse &&
        permission != LocationPermission.always) {
      throw Exception('Allow location access to use your current position.');
    }

    final position = await Geolocator.getCurrentPosition();
    return LatLng(position.latitude, position.longitude);
  }

  // Uses the phone's current GPS position as the route starting point.
  Future<void> _useCurrentLocation() async {
    try {
      final location = await _getCurrentLocation();
      if (!mounted) return;
      _originSearchTimer?.cancel();
      _originSearchVersion++;
      setState(() {
        _currentLocation = location;
        _originController.text = 'Current location';
        _selectedOrigin = null;
        _originSuggestions = const [];
      });
      _mapController.move(location, 15);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
        ),
      );
    }
  }

  // Searches for start or destination suggestions after the rider stops typing.
  void _searchPlaces(String query, {required bool isOrigin}) {
    final trimmedQuery = query.trim();
    final searchVersion = isOrigin
        ? ++_originSearchVersion
        : ++_destinationSearchVersion;
    final timer = isOrigin ? _originSearchTimer : _destinationSearchTimer;
    timer?.cancel();

    setState(() {
      if (isOrigin) {
        _selectedOrigin = null;
        _originSuggestions = const [];
      } else {
        _selectedDestination = null;
        _destinationSuggestions = const [];
      }
    });

    if (trimmedQuery.length < 3) return;
    final nextTimer = Timer(const Duration(milliseconds: 400), () async {
      try {
        final suggestions = await PlaceService.searchLocations(
          trimmedQuery,
          near: _currentLocation ?? _mapController.camera.center,
        );
        if (!mounted) return;
        if (isOrigin &&
            searchVersion == _originSearchVersion &&
            _originController.text.trim() == trimmedQuery) {
          setState(() => _originSuggestions = suggestions);
        } else if (!isOrigin &&
            searchVersion == _destinationSearchVersion &&
            _destinationController.text.trim() == trimmedQuery) {
          setState(() => _destinationSuggestions = suggestions);
        }
      } catch (_) {
        if (!mounted) return;
        if (isOrigin && searchVersion == _originSearchVersion) {
          setState(() => _originSuggestions = const []);
        } else if (!isOrigin && searchVersion == _destinationSearchVersion) {
          setState(() => _destinationSuggestions = const []);
        }
      }
    });

    if (isOrigin) {
      _originSearchTimer = nextTimer;
    } else {
      _destinationSearchTimer = nextTimer;
    }
  }

  // Saves the selected suggestion so route planning can use its coordinates.
  void _selectPlace(PlaceSuggestion suggestion, {required bool isOrigin}) {
    setState(() {
      if (isOrigin) {
        _originController.text = suggestion.label;
        _selectedOrigin = suggestion;
        _originSuggestions = const [];
      } else {
        _destinationController.text = suggestion.label;
        _selectedDestination = suggestion;
        _destinationSuggestions = const [];
      }
    });
    FocusScope.of(context).unfocus();
  }

  void _clearPlannedRoute() {
    _routeStart = null;
    _routeEnd = null;
    _routePoints = const [];
    _routeSegments = const [];
    _fullRouteSegments = const [];
    _routeProgressMeters = 0;
    _trainRouteLegs = const [];
    _directions = const [];
    _routeSummary = 'Search for a destination to plan your ride.';
    _routeDistanceMeters = 0;
    _routeDurationSeconds = 0;
    _routeArrival = null;
    _routeUsesTrain = false;
    _trainRouteStations = const [];
    _nextDirectionIndex = 0;
    _showAllDirections = false;
    _showNavigationPanel = false;
    _navPanelExpanded = false;
    _navigationMessage = '';
    _lastRecalculation = null;
  }

  void _editRouteSearch() {
    setState(() {
      _clearPlannedRoute();
      _editingSearch = true;
    });
  }

  // Loads the MTA route network once and reuses it for train route searches.
  Future<MtaSubwayData> _loadMtaSubwayData() async {
    final loaded = _mtaSubwayData;
    if (loaded != null) return loaded;
    if (mounted) setState(() => _isLoadingMta = true);
    try {
      final data = await MtaSubwayService.load();
      if (mounted) setState(() => _mtaSubwayData = data);
      return data;
    } finally {
      if (mounted) setState(() => _isLoadingMta = false);
    }
  }

  // Resolves the start/end points, plans bike and optional train routes, then displays the best result.
  Future<void> _planRoute() async {
    final origin = _originController.text.trim();
    final destination = _destinationController.text.trim();
    if (destination.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a destination first.')),
      );
      return;
    }
    final useTrains = _includeTrains;

    setState(() {
      _clearPlannedRoute();
      _isLoading = true;
      _routeSummary = useTrains
          ? 'Loading MTA route data and planning your trip...'
          : 'Finding a bike route...';
    });

    try {
      final start = origin.toLowerCase() == 'current location'
          ? (_currentLocation ?? await _getCurrentLocation())
          : (_selectedOrigin?.label == origin
                ? _selectedOrigin!.point
                : await PlaceService.findLocation(
                    origin,
                    near: _currentLocation ?? _mapController.camera.center,
                  ));
      final end = _selectedDestination?.label == destination
          ? _selectedDestination!.point
          : await PlaceService.findLocation(
              destination,
              near: _currentLocation ?? _mapController.camera.center,
            );
      final mtaData = useTrains ? await _loadMtaSubwayData() : null;
      final trainStations = mtaData?.nearestStationPair(start: start, end: end);
      // With trains on, a bike-only route that cannot be planned should not
      // rule out a train trip, so its error is kept until both are tried.
      RouteResult? bikeRoute;
      Object? bikeError;
      try {
        bikeRoute = await RouteService.planBikeRoute(
          start: start,
          end: end,
          avoidFerries: _avoidFerries,
          preferences: _routePreferences,
        );
      } catch (error) {
        if (!useTrains) rethrow;
        bikeError = error;
      }
      RouteResult? route = bikeRoute;
      String? notice;
      if (useTrains) {
        // A train trip that cannot be planned falls back to riding.
        RouteResult? trainRoute;
        try {
          final data = mtaData;
          final stations = trainStations;
          if (data != null && stations != null) {
            trainRoute = await RouteService.planBikeTrainRoute(
              start: start,
              end: end,
              mtaData: data,
              boardingStation: stations.boarding,
              exitStation: stations.exit,
              avoidFerries: _avoidFerries,
              preferences: _routePreferences,
            );
          }
        } catch (_) {
          trainRoute = null;
        }
        if (bikeRoute == null && trainRoute == null) {
          throw bikeError ?? Exception('No bike route was returned.');
        }
        final choice = RouteService.chooseTripRoute(
          bikeRoute: bikeRoute,
          trainRoute: trainRoute,
          preferences: _routePreferences,
        );
        route = choice.route;
        notice = choice.notice;
      }
      if (route == null) throw Exception('No bike route was returned.');
      final plannedRoute = route;
      final message = [
        plannedRoute.notice,
        notice,
      ].whereType<String>().join(' ');

      if (!mounted) return;
      setState(() {
        _routeStart = start;
        _routeEnd = end;
        _routePoints = plannedRoute.points;
        _fullRouteSegments = plannedRoute.segments.isEmpty
            ? [plannedRoute.points]
            : plannedRoute.segments;
        _routeSegments = _fullRouteSegments;
        _routeProgressMeters = 0;
        _trainRouteLegs = plannedRoute.trainLegs;
        _directions = plannedRoute.directions;
        _routeSummary = plannedRoute.summary;
        _routeDistanceMeters = plannedRoute.distanceMeters;
        _routeDurationSeconds = plannedRoute.durationSeconds;
        _routeArrival = plannedRoute.arrival;
        _routeUsesTrain = plannedRoute.trainLegs.isNotEmpty;
        _trainRouteStations = plannedRoute.trainStations;
        _nextDirectionIndex = 0;
        _showAllDirections = false;
        _navigationMessage = message;
        _isLoading = false;
        _showNavigationPanel = true;
        _editingSearch = false;
      });

      _mapController.move(
        LatLng(
          (start.latitude + end.latitude) / 2,
          (start.longitude + end.longitude) / 2,
        ),
        13,
      );
    } catch (error) {
      if (!mounted) return;
      final message = error.toString().replaceFirst('Exception: ', '');
      setState(() {
        _routeSummary = message;
        _routePoints = const [];
        _routeSegments = const [];
        _fullRouteSegments = const [];
        _routeProgressMeters = 0;
        _trainRouteLegs = const [];
        _routeStart = null;
        _routeEnd = null;
        _routeUsesTrain = false;
        _trainRouteStations = const [];
        _isLoading = false;
        _showNavigationPanel = false;
      });
      // The summary is only drawn inside the route panel, which is hidden
      // now, so the error is shown here instead.
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  // Waze-style camera: zoomed in, rotated so the direction of travel points up,
  // with the rider shown in the lower part of the screen.
  void _followRider(LatLng location, {double? heading}) {
    if (heading != null && heading >= 0) _heading = heading;
    const lookAheadMeters = 55.0;
    final center = const Distance().offset(location, lookAheadMeters, _heading);
    _mapController.moveAndRotate(center, 18, -_heading);
  }

  double _initialHeading(LatLng location) {
    final target = _directions.isNotEmpty
        ? _directions.first.endLocation
        : (_routePoints.length > 1 ? _routePoints[1] : null);
    if (target == null) return 0;
    final bearing = const Distance().bearing(location, target);
    return (bearing + 360) % 360;
  }

  // Starts GPS updates and begins following the route currently on the map.
  Future<void> _startNavigation() async {
    if (_routePoints.isEmpty || _routeEnd == null) return;

    try {
      final location = await _getCurrentLocation();
      if (!mounted) return;
      await _positionSubscription?.cancel();
      setState(() {
        _currentLocation = location;
        _isNavigating = true;
        // Start with the compact panel; the rider can reopen the full list.
        _showAllDirections = false;
        _navigationMessage = '';
        _navPanelExpanded = false;
        _nextDirectionIndex = 0;
      });
      _routeTrimTimer?.cancel();
      _routeTrimTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _trimRouteBehindRider(),
      );
      _trimRouteBehindRider();
      _followRider(location, heading: _initialHeading(location));
      _positionSubscription =
          Geolocator.getPositionStream(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 5,
            ),
          ).listen(
            _handlePosition,
            onError: (Object error) {
              if (!mounted) return;
              _routeTrimTimer?.cancel();
              _routeTrimTimer = null;
              setState(() {
                _isNavigating = false;
                _navigationMessage =
                    'Location updates stopped. Check location permission.';
              });
            },
          );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
        ),
      );
    }
  }

  // Stops GPS updates and clears the active navigation state.
  Future<void> _stopNavigation() async {
    _routeTrimTimer?.cancel();
    _routeTrimTimer = null;
    await _positionSubscription?.cancel();
    _positionSubscription = null;
    if (!mounted) return;
    setState(() {
      _isNavigating = false;
      _isRecalculating = false;
      _clearPlannedRoute();
    });
    _mapController.rotate(0);
  }

  void _trimRouteBehindRider() {
    if (!mounted || !_isNavigating || _fullRouteSegments.isEmpty) return;
    if (_routeUsesTrain &&
        _nextDirectionIndex < _directions.length &&
        _directions[_nextDirectionIndex].trainLeg != null) {
      return;
    }

    final location = _currentLocation;
    if (location == null) return;

    final trimmed = RouteService.trimPassedRouteSegments(
      segments: _fullRouteSegments,
      location: location,
      previousProgressMeters: _routeProgressMeters,
    );
    if (trimmed.progressMeters <= _routeProgressMeters + 0.2) return;

    setState(() {
      _routeSegments = trimmed.segments;
      _routeProgressMeters = trimmed.progressMeters;
    });
  }

  // Updates the rider marker, distance to the next step, and off-route checks.
  void _handlePosition(Position position) {
    if (!mounted || !_isNavigating) return;
    final location = LatLng(position.latitude, position.longitude);
    _updateNextDirection(location);
    setState(() => _currentLocation = location);
    _followRider(
      location,
      heading: position.speed > 0.8 && position.heading >= 0
          ? position.heading
          : null,
    );

    final now = DateTime.now();
    final lastRecalculation = _lastRecalculation;
    final canRecalculate =
        lastRecalculation == null ||
        now.difference(lastRecalculation) >= const Duration(seconds: 12);
    if (!_routeUsesTrain &&
        !_isRecalculating &&
        canRecalculate &&
        _routePoints.isNotEmpty &&
        _distanceFromRoute(location) > 50) {
      _lastRecalculation = now;
      _recalculateRoute(location);
    }
  }

  // Moves to the next instruction when the rider reaches the current step.
  void _updateNextDirection(LatLng location) {
    while (_nextDirectionIndex < _directions.length - 1) {
      final point = _directions[_nextDirectionIndex].endLocation;
      if (point == null ||
          const Distance().as(LengthUnit.Meter, location, point) > 25) {
        break;
      }
      _nextDirectionIndex++;
    }
  }

  // Measures how far the current GPS position is from the planned route.
  double _distanceFromRoute(LatLng location) {
    final distance = const Distance();
    var closest = double.infinity;
    for (final point in _routePoints) {
      final meters = distance.as(LengthUnit.Meter, location, point);
      if (meters < closest) closest = meters;
    }
    return closest;
  }

  // Requests a new bike route when the rider has moved too far off course.
  Future<void> _recalculateRoute(LatLng location) async {
    final destination = _routeEnd;
    if (destination == null) return;
    setState(() {
      _isRecalculating = true;
      _navigationMessage = 'Recalculating route...';
    });

    RouteResult? result;
    String? errorMessage;
    try {
      result = await RouteService.planBikeRoute(
        start: location,
        end: destination,
        avoidFerries: _avoidFerries,
        preferences: _routePreferences,
      );
    } catch (_) {
      errorMessage = 'Could not update route. Staying on the current route.';
    }

    if (!mounted) return;
    setState(() {
      _isRecalculating = false;
      if (result != null && _isNavigating) {
        _routeStart = location;
        _routePoints = result.points;
        _fullRouteSegments = [result.points];
        _routeSegments = _fullRouteSegments;
        _routeProgressMeters = 0;
        _trainRouteLegs = const [];
        _directions = result.directions;
        _routeSummary = result.summary;
        _routeDistanceMeters = result.distanceMeters;
        _routeDurationSeconds = result.durationSeconds;
        _routeArrival = null;
        _routeUsesTrain = false;
        _trainRouteStations = const [];
        _nextDirectionIndex = 0;
        _showAllDirections = false;
        _navigationMessage = result.notice ?? 'Route updated';
      } else if (errorMessage != null) {
        _navigationMessage = errorMessage;
      }
    });
  }

  // Shows live departures and estimated route information for a station.
  void _showMtaStationDetails(MtaStation station, MtaTrainLeg? nextLeg) {
    final data = _mtaSubwayData;
    if (data == null) return;
    final liveArrivals = nextLeg == null
        ? null
        : MtaRealtimeService.instance.subwayArrivals(
            stopId: station.id,
            route: nextLeg.route,
          );
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                station.name,
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              if (station.routes.isEmpty)
                const Text('No subway service found')
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final route in station.routes)
                      CircleAvatar(
                        radius: 14,
                        backgroundColor: AppColors.blue,
                        child: Text(
                          route,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                  ],
                ),
              const SizedBox(height: 12),
              if (liveArrivals != null) ...[
                Text(
                  'Live ${nextLeg!.route} arrivals',
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                FutureBuilder<List<MtaRealtimeArrival>>(
                  future: liveArrivals,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      );
                    }
                    if (snapshot.hasError) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          'Live arrivals unavailable: ${snapshot.error}',
                          style: const TextStyle(color: AppColors.muted),
                        ),
                      );
                    }
                    final live = snapshot.data ?? const [];
                    if (live.isEmpty) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('No live arrivals reported right now.'),
                      );
                    }
                    return Column(
                      children: [
                        for (final arrival in live)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            leading: CircleAvatar(
                              radius: 16,
                              backgroundColor: AppColors.blue,
                              child: Text(
                                arrival.route,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            title: Text(
                              arrival.destination.isEmpty
                                  ? 'Train arrival'
                                  : arrival.destination,
                            ),
                            trailing: Text(
                              arrival.minutes == 0
                                  ? 'Now'
                                  : '${arrival.minutes} min',
                            ),
                          ),
                      ],
                    );
                  },
                ),
                const Divider(),
              ],
              if (nextLeg != null) ...[
                Text(
                  'Route estimate',
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
              ],
              if (nextLeg == null)
                Text('Trip ends here at ${station.name}; no onward departures.')
              else
                Text(
                  'Take the ${nextLeg.route} toward ${nextLeg.headsign} to '
                  '${nextLeg.toStation}. Times are estimates; use live arrivals.',
                ),
              const SizedBox(height: 4),
              const Text(
                'Route comes from MTA data. Travel times are estimated; '
                'live arrivals depend on the MTA feed.',
                style: TextStyle(fontSize: 12, color: AppColors.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showNearbyFerryArrivals() async {
    try {
      final location = _currentLocation ?? await _getCurrentLocation();
      final stops = await MtaRealtimeService.instance.ferryStops();
      if (!mounted) return;
      if (_currentLocation == null) {
        setState(() => _currentLocation = location);
      }

      final nearest = [
        for (final stop in stops)
          (
            stop: stop,
            distance: const Distance().as(
              LengthUnit.Meter,
              location,
              LatLng(stop.latitude, stop.longitude),
            ),
          ),
      ]..sort((a, b) => a.distance.compareTo(b.distance));
      final nearby = [
        for (final entry in nearest.take(4))
          (
            stop: entry.stop,
            distance: entry.distance,
            arrivals: MtaRealtimeService.instance.ferryArrivals(entry.stop.id),
          ),
      ];

      if (nearby.isEmpty) {
        throw const MtaRealtimeApiException(
          502,
          'No NYC Ferry stops were returned.',
        );
      }

      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (context) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.65,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Text(
                    'Nearby ferry arrivals',
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      for (final entry in nearby) ...[
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.directions_boat,
                            color: AppColors.blue,
                          ),
                          title: Text(entry.stop.name),
                          subtitle: Text(
                            '${(entry.distance / 1000).toStringAsFixed(1)} km away',
                          ),
                        ),
                        FutureBuilder<List<MtaRealtimeArrival>>(
                          future: entry.arrivals,
                          builder: (context, snapshot) {
                            if (snapshot.connectionState ==
                                ConnectionState.waiting) {
                              return const Padding(
                                padding: EdgeInsets.only(bottom: 12),
                                child: Center(
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              );
                            }
                            if (snapshot.hasError) {
                              return Padding(
                                padding: const EdgeInsets.only(
                                  left: 16,
                                  bottom: 12,
                                ),
                                child: Text(
                                  'Arrivals unavailable: ${snapshot.error}',
                                  style: const TextStyle(
                                    color: AppColors.muted,
                                  ),
                                ),
                              );
                            }
                            final arrivals = snapshot.data ?? const [];
                            if (arrivals.isEmpty) {
                              return const Padding(
                                padding: EdgeInsets.only(left: 16, bottom: 12),
                                child: Text('No upcoming arrivals reported.'),
                              );
                            }
                            return Column(
                              children: [
                                for (final arrival in arrivals.take(3))
                                  ListTile(
                                    dense: true,
                                    contentPadding: const EdgeInsets.only(
                                      left: 16,
                                    ),
                                    title: Text(
                                      arrival.route.isEmpty
                                          ? 'Ferry'
                                          : arrival.route,
                                    ),
                                    subtitle: Text(
                                      arrival.destination.isEmpty
                                          ? 'Live arrival'
                                          : arrival.destination,
                                    ),
                                    trailing: Text(
                                      arrival.minutes == 0
                                          ? 'Now'
                                          : '${arrival.minutes} min',
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                        const Divider(),
                      ],
                      const Text(
                        'Times are provided by the live NYC Ferry feed.',
                        style: TextStyle(fontSize: 12, color: AppColors.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
        ),
      );
    }
  }

  // Finds the next train leg that leaves the selected station.
  MtaTrainLeg? _nextTrainLegFrom(String stationId) {
    for (final leg in _trainRouteLegs) {
      if (leg.fromStationId == stationId) return leg;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final activeInstruction = _directions.isNotEmpty
        ? _directions[_nextDirectionIndex.clamp(0, _directions.length - 1)]
        : null;
    final distanceToNextStep =
        _currentLocation != null && activeInstruction?.endLocation != null
        ? const Distance().as(
            LengthUnit.Meter,
            _currentLocation!,
            activeInstruction!.endLocation!,
          )
        : null;
    final progress = _isNavigating && _directions.isNotEmpty
        ? TripProgress.compute(
            stepMeters: [
              for (final step in _directions)
                step.trainLeg != null
                    ? TripProgress.pathLength(step.trainLeg!.pathPoints)
                    : step.distanceMeters,
            ],
            activeIndex: _nextDirectionIndex,
            distanceToActive: distanceToNextStep,
            now: DateTime.now(),
            routeMeters: _routeDistanceMeters,
            routeSeconds: _routeDurationSeconds,
            scheduledArrival: _routeArrival,
          )
        : null;
    final markers = <Marker>[];
    if (_routeStart != null) {
      markers.add(
        Marker(
          point: _routeStart!,
          width: 36,
          height: 36,
          child: const Icon(
            Icons.trip_origin,
            color: AppColors.green,
            size: 28,
          ),
        ),
      );
    }
    if (_routeEnd != null) {
      markers.add(
        Marker(
          point: _routeEnd!,
          width: 40,
          height: 40,
          child: const Icon(Icons.location_on, color: AppColors.red, size: 38),
        ),
      );
    }
    if (_routeUsesTrain && _trainRouteStations.isNotEmpty) {
      for (var index = 0; index < _trainRouteStations.length; index++) {
        final station = _trainRouteStations[index];
        final isBoarding = index == 0;
        final isExit = index == _trainRouteStations.length - 1;
        // A transfer station is drawn in the color of the train you change to.
        final transferColor = index < _trainRouteLegs.length
            ? legColor(_trainRouteLegs, index)
            : AppColors.blue;
        markers.add(
          Marker(
            point: station.point,
            width: 36,
            height: 36,
            child: GestureDetector(
              onTap: () => _showMtaStationDetails(
                station,
                _nextTrainLegFrom(station.id),
              ),
              child: isBoarding
                  ? Icon(
                      Icons.train,
                      color: _trainRouteLegs.isEmpty
                          ? AppColors.blue
                          : legColor(_trainRouteLegs, 0),
                      size: 28,
                    )
                  : isExit
                  ? const Icon(
                      Icons.location_on,
                      color: AppColors.blue,
                      size: 32,
                    )
                  : Container(
                      margin: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: transferColor,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: const [
                          BoxShadow(color: Colors.black38, blurRadius: 4),
                        ],
                      ),
                      child: Icon(
                        Icons.transfer_within_a_station,
                        color: textColorOn(transferColor),
                        size: 21,
                      ),
                    ),
            ),
          ),
        );
      }
    }
    if (_currentLocation != null) {
      markers.add(
        Marker(
          point: _currentLocation!,
          width: _isNavigating ? 48 : 24,
          height: _isNavigating ? 48 : 24,
          rotate: true,
          child: _isNavigating
              ? Container(
                  decoration: BoxDecoration(
                    color: AppColors.blue,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 3),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.blue.withValues(alpha: 0.35),
                        blurRadius: 12,
                        spreadRadius: 4,
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.navigation,
                    color: Colors.white,
                    size: 28,
                  ),
                )
              : Container(
                  decoration: BoxDecoration(
                    color: AppColors.blue,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 4),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.blue.withValues(alpha: 0.35),
                        blurRadius: 10,
                        spreadRadius: 6,
                      ),
                    ],
                  ),
                ),
        ),
      );
    }

    final communityLines = <Polyline>[
      for (final path in _communityPaths)
        if (path.points.length > 1 &&
            (path.isVerified || (path.isPending && path.submittedByMe)))
          Polyline(
            points: path.polyline,
            strokeWidth: 4,
            color: path.isVerified ? AppColors.green : AppColors.amber,
          ),
    ];

    final hasRoutePanel = _showNavigationPanel && _routePoints.isNotEmpty;
    final panelVisible = hasRoutePanel && !_editingSearch;
    final searchVisible = !_isNavigating && !panelVisible;

    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: const MapOptions(
              initialCenter: LatLng(40.7128, -74.0060),
              initialZoom: 12,
            ),
            children: [
              TileLayer(
                urlTemplate: cartoApikey.isEmpty
                    ? 'https://tile.openstreetmap.org/{z}/{x}/{y}.png'
                    : Theme.of(context).brightness == Brightness.dark
                    ? 'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png?key=$cartoApikey'
                    : 'https://{s}.basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}{r}.png?key=$cartoApikey',
                subdomains: cartoApikey.isEmpty
                    ? const <String>[]
                    : const ['a', 'b', 'c', 'd'],
                retinaMode: RetinaMode.isHighDensity(context),
                userAgentPackageName: 'com.example.bike_nav',
              ),
              if (_routePoints.isNotEmpty)
                PolylineLayer(
                  polylines: [
                    for (final segment in _routeSegments)
                      if (segment.length > 1)
                        Polyline(
                          points: segment,
                          strokeWidth: 9,
                          color: Colors.white,
                          strokeJoin: StrokeJoin.round,
                          strokeCap: StrokeCap.round,
                        ),
                    for (var i = 0; i < _routeSegments.length; i++)
                      if (_routeSegments[i].length > 1)
                        Polyline(
                          points: _routeSegments[i],
                          strokeWidth: 6,
                          color: AppColors.blue,
                          strokeJoin: StrokeJoin.round,
                          strokeCap: StrokeCap.round,
                        ),
                  ],
                ),
              if (_trainRouteLegs.isNotEmpty)
                PolylineLayer(
                  polylines: [
                    for (var index = 0; index < _trainRouteLegs.length; index++)
                      if (_trainRouteLegs[index].pathPoints.length > 1)
                        Polyline(
                          points: _trainRouteLegs[index].pathPoints,
                          strokeWidth: 11,
                          color: Colors.white,
                          strokeJoin: StrokeJoin.round,
                          strokeCap: StrokeCap.round,
                        ),
                    for (var index = 0; index < _trainRouteLegs.length; index++)
                      if (_trainRouteLegs[index].pathPoints.length > 1)
                        Polyline(
                          points: _trainRouteLegs[index].pathPoints,
                          strokeWidth: 7,
                          color: legColor(_trainRouteLegs, index),
                          strokeJoin: StrokeJoin.round,
                          strokeCap: StrokeCap.round,
                        ),
                  ],
                ),
              if (communityLines.isNotEmpty)
                PolylineLayer(polylines: communityLines),
              if (markers.isNotEmpty) MarkerLayer(markers: markers),
            ],
          ),
          if (searchVisible)
            Align(
              alignment: Alignment.bottomCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _locationButton(),
                  SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                      child: Material(
                        elevation: 6,
                        shadowColor: Colors.black45,
                        color: Theme.of(context).colorScheme.surface,
                        borderRadius: BorderRadius.circular(24),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 6, 8, 10),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight:
                                  MediaQuery.sizeOf(context).height * 0.55,
                            ),
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 34,
                                    height: 4,
                                    margin: const EdgeInsets.only(
                                      top: 6,
                                      bottom: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.outline,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                  if (hasRoutePanel)
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                        onPressed: () => setState(() {
                                          _editingSearch = false;
                                          _originSuggestions = const [];
                                          _destinationSuggestions = const [];
                                          FocusScope.of(context).unfocus();
                                        }),
                                        icon: const Icon(Icons.arrow_back),
                                        label: const Text('Back to route'),
                                      ),
                                    ),
                                  Row(
                                    children: [
                                      const Icon(
                                        Icons.trip_origin,
                                        color: AppColors.green,
                                        size: 20,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: TextField(
                                          controller: _originController,
                                          textInputAction: TextInputAction.next,
                                          onChanged: (value) => _searchPlaces(
                                            value,
                                            isOrigin: true,
                                          ),
                                          decoration: const InputDecoration(
                                            hintText: 'Starting point',
                                            filled: false,
                                            border: InputBorder.none,
                                            enabledBorder: InputBorder.none,
                                            focusedBorder: InputBorder.none,
                                            isDense: true,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip:
                                            'Use current location as start',
                                        onPressed: _useCurrentLocation,
                                        icon: const Icon(
                                          Icons.my_location,
                                          color: AppColors.green,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (_originSuggestions.isNotEmpty)
                                    _buildSuggestionList(
                                      _originSuggestions,
                                      isOrigin: true,
                                    ),
                                  const Divider(height: 1, indent: 30),
                                  Row(
                                    children: [
                                      const Icon(
                                        Icons.location_on,
                                        color: AppColors.red,
                                        size: 22,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: TextField(
                                          controller: _destinationController,
                                          textInputAction:
                                              TextInputAction.search,
                                          onChanged: (value) => _searchPlaces(
                                            value,
                                            isOrigin: false,
                                          ),
                                          onSubmitted: (_) => _planRoute(),
                                          decoration: const InputDecoration(
                                            hintText: 'Where to?',
                                            filled: false,
                                            border: InputBorder.none,
                                            enabledBorder: InputBorder.none,
                                            focusedBorder: InputBorder.none,
                                            isDense: true,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Plan bike route',
                                        onPressed: _isLoading
                                            ? null
                                            : _planRoute,
                                        icon: _isLoading
                                            ? const SizedBox(
                                                width: 20,
                                                height: 20,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                    ),
                                              )
                                            : const Icon(Icons.search),
                                      ),
                                    ],
                                  ),
                                  if (_destinationSuggestions.isNotEmpty)
                                    _buildSuggestionList(
                                      _destinationSuggestions,
                                      isOrigin: false,
                                    ),
                                  const Divider(height: 1),
                                  Padding(
                                    padding: const EdgeInsets.only(top: 8),
                                    child: Row(
                                      spacing: 10,
                                      children: [
                                        ActionChip(
                                          avatar: const Icon(
                                            Icons.tune,
                                            size: 18,
                                          ),
                                          label: Text(
                                            _activeFilterCount == 0
                                                ? 'Filters'
                                                : 'Filters · $_activeFilterCount',
                                          ),
                                          backgroundColor:
                                              _activeFilterCount == 0
                                              ? null
                                              : AppColors.blueTint,
                                          onPressed: _isNavigating || _isLoading
                                              ? null
                                              : _showFiltersSheet,
                                        ),
                                        Expanded(
                                          child: Text(
                                            _isLoadingMta
                                                ? 'Loading MTA route data...'
                                                : _activeFilterSummary,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: AppColors.muted,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_isNavigating && activeInstruction != null)
            Positioned(
              top: 0,
              left: 12,
              right: 12,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _buildNavigationBanner(
                    activeInstruction,
                    distanceToNextStep,
                  ),
                ),
              ),
            ),
          Positioned(
            top: 0,
            left: 12,
            child: SafeArea(
              child: Padding(
                padding: EdgeInsets.only(top: _isNavigating ? 124 : 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface
                        .withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Map data: OpenStreetMap contributors, CARTO',
                    style: Theme.of(context).textTheme.labelSmall
                        ?.copyWith(color: AppColors.muted, fontSize: 10),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            right: 12,
            child: SafeArea(
              child: Padding(
                padding: EdgeInsets.only(top: _isNavigating ? 124 : 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  spacing: 10,
                  children: [
                    if (!_isNavigating)
                      Material(
                        elevation: 4,
                        shape: const CircleBorder(),
                        color: Theme.of(context).colorScheme.surface,
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: PopupMenuButton<String>(
                            tooltip: 'Account',
                            offset: const Offset(0, 44),
                            onSelected: (action) async {
                              if (action == 'add_path') {
                                await Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => AddPathScreen(
                                      userEmail: widget.userEmail,
                                    ),
                                  ),
                                );
                                _loadCommunityPaths();
                                return;
                              }
                              if (action == 'community_paths') {
                                await Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => CommunityPathsScreen(
                                      userEmail: widget.userEmail,
                                      near: _currentLocation,
                                    ),
                                  ),
                                );
                                _loadCommunityPaths();
                                return;
                              }
                              if (action == 'bike_profile') {
                                await Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => BikeProfileScreen(
                                      userEmail: widget.userEmail,
                                    ),
                                  ),
                                );
                                await _loadBikeProfile();
                                return;
                              }
                              if (action == 'ferry_arrivals') {
                                await _showNearbyFerryArrivals();
                                return;
                              }
                              final navigator = Navigator.of(context);
                              await AuthService.signOut();
                              if (!mounted) return;
                              navigator.pushAndRemoveUntil(
                                MaterialPageRoute(
                                  builder: (_) => const AuthScreen(),
                                ),
                                (route) => false,
                              );
                            },
                            itemBuilder: (context) => const [
                              PopupMenuItem(
                                value: 'add_path',
                                child: ListTile(
                                  leading: Icon(Icons.add_road),
                                  title: Text('Add Path'),
                                  contentPadding: EdgeInsets.zero,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'community_paths',
                                child: ListTile(
                                  leading: Icon(Icons.route),
                                  title: Text('Community paths'),
                                  contentPadding: EdgeInsets.zero,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'bike_profile',
                                child: ListTile(
                                  leading: Icon(Icons.pedal_bike),
                                  title: Text('Bike profile'),
                                  contentPadding: EdgeInsets.zero,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'ferry_arrivals',
                                child: ListTile(
                                  leading: Icon(Icons.directions_boat),
                                  title: Text('Nearby ferry arrivals'),
                                  contentPadding: EdgeInsets.zero,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'log_out',
                                child: ListTile(
                                  leading: Icon(Icons.logout),
                                  title: Text('Log out'),
                                  contentPadding: EdgeInsets.zero,
                                ),
                              ),
                            ],
                            child: Center(
                              child: CircleAvatar(
                                radius: 18,
                                backgroundColor: AppColors.blue,
                                child: Text(
                                  widget.userEmail.isEmpty
                                      ? '?'
                                      : widget.userEmail[0].toUpperCase(),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (!searchVisible && !panelVisible)
            Positioned(
              right: 0,
              left: 0,
              bottom: 0,
              child: SafeArea(top: false, child: _locationButton()),
            ),
          if (panelVisible)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _locationButton(),
                  SafeArea(
                    top: false,
                    child: Container(
                      constraints: BoxConstraints(
                        maxHeight: _showAllDirections
                            ? MediaQuery.sizeOf(context).height * 0.65
                            : 300,
                      ),
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(28),
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Colors.black26,
                            blurRadius: 12,
                            offset: Offset(0, -3),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _isNavigating
                                ? () => setState(() {
                                    _navPanelExpanded = !_navPanelExpanded;
                                    if (!_navPanelExpanded) {
                                      _showAllDirections = false;
                                    }
                                  })
                                : null,
                            onVerticalDragEnd: _isNavigating
                                ? (details) {
                                    final velocity =
                                        details.primaryVelocity ?? 0;
                                    if (velocity < -300) {
                                      setState(() => _navPanelExpanded = true);
                                    } else if (velocity > 300) {
                                      setState(() {
                                        _navPanelExpanded = false;
                                        _showAllDirections = false;
                                      });
                                    }
                                  }
                                : null,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Center(
                                  child: Container(
                                    width: 34,
                                    height: 4,
                                    margin: const EdgeInsets.symmetric(
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.outline,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                ),
                                if (progress != null) ...[
                                  const SizedBox(height: 10),
                                  _buildNavStats(progress),
                                  const SizedBox(height: 6),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 6),
                          if (!_isNavigating)
                            Row(
                              children: [
                                const Icon(
                                  Icons.directions_bike,
                                  color: AppColors.blue,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    _summaryParts.first,
                                    maxLines: _trainRouteLegs.isNotEmpty
                                        ? 2
                                        : null,
                                    overflow: _trainRouteLegs.isNotEmpty
                                        ? TextOverflow.ellipsis
                                        : null,
                                    style:
                                        (_trainRouteLegs.isNotEmpty
                                                ? Theme.of(context)
                                                      .textTheme
                                                      .titleMedium
                                                : Theme.of(context)
                                                      .textTheme
                                                      .titleLarge)
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                  ),
                                ),
                                if (!_isNavigating)
                                  IconButton(
                                    tooltip: 'Edit search',
                                    onPressed: _editRouteSearch,
                                    icon: const Icon(Icons.edit_outlined),
                                  ),
                              ],
                            ),
                          if (_routePoints.isNotEmpty &&
                              (!_isNavigating || _navPanelExpanded)) ...[
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton.icon(
                                onPressed: _isNavigating
                                    ? _stopNavigation
                                    : _startNavigation,
                                icon: Icon(
                                  _isNavigating ? Icons.stop : Icons.navigation,
                                ),
                                label: Text(
                                  _isNavigating
                                      ? 'Stop navigation'
                                      : 'Start navigation',
                                ),
                              ),
                            ),
                          ],
                          Flexible(
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (!_isNavigating &&
                                      _summaryParts.length > 1) ...[
                                    const SizedBox(height: 6),
                                    for (final part in _summaryParts.skip(1))
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 2,
                                        ),
                                        child: Text(
                                          part,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                color: AppColors.muted,
                                              ),
                                        ),
                                      ),
                                  ],
                                  if (_trainRouteLegs.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    RouteLegend(legs: _trainRouteLegs),
                                  ],
                                  if (_navigationMessage.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        _navigationMessage,
                                        style: Theme.of(context)
                                            .textTheme
                                            .labelMedium
                                            ?.copyWith(color: AppColors.muted),
                                      ),
                                    ),
                                  ],
                                  if (_directions.isNotEmpty &&
                                      (!_isNavigating ||
                                          _navPanelExpanded)) ...[
                                    const SizedBox(height: 8),
                                    if (_isNavigating
                                        ? _directions.length -
                                                  _nextDirectionIndex >
                                              0
                                        : _directions.length -
                                                  _nextDirectionIndex >
                                              4)
                                      Align(
                                        alignment: Alignment.centerLeft,
                                        child: TextButton.icon(
                                          onPressed: () => setState(
                                            () => _showAllDirections =
                                                !_showAllDirections,
                                          ),
                                          icon: Icon(
                                            _showAllDirections
                                                ? Icons.expand_less
                                                : Icons.expand_more,
                                          ),
                                          label: Text(
                                            _showAllDirections
                                                ? 'Show fewer directions'
                                                : 'Show all ${_directions.length - _nextDirectionIndex} directions',
                                          ),
                                        ),
                                      ),
                                    for (
                                      var index = _nextDirectionIndex;
                                      index < _directions.length &&
                                          (_showAllDirections ||
                                              (!_isNavigating &&
                                                  index <
                                                      _nextDirectionIndex + 4));
                                      index++
                                    )
                                      if (_directions[index].trainLeg
                                          case final trainLeg?)
                                        TrainDirectionTile(
                                          leg: trainLeg,
                                          previousLeg: index > 0
                                              ? _directions[index - 1].trainLeg
                                              : null,
                                          color: legColor(
                                            _trainRouteLegs,
                                            math.max(
                                              0,
                                              _trainRouteLegs.indexOf(trainLeg),
                                            ),
                                          ),
                                          highlighted:
                                              index == _nextDirectionIndex,
                                        )
                                      else
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 5,
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                index == _nextDirectionIndex
                                                    ? Icons.arrow_forward
                                                    : Icons.turn_right,
                                                size: 17,
                                                color:
                                                    index == _nextDirectionIndex
                                                    ? AppColors.blue
                                                    : AppColors.muted,
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  _directions[index].text,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontWeight:
                                                        index ==
                                                            _nextDirectionIndex
                                                        ? FontWeight.w600
                                                        : FontWeight.normal,
                                                  ),
                                                ),
                                              ),
                                              Text(
                                                RouteService.formatDistance(
                                                  _directions[index]
                                                      .distanceMeters,
                                                ),
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .labelSmall,
                                              ),
                                            ],
                                          ),
                                        ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // Train routes have a long summary: the first part is the headline and the
  // rest is shown as smaller detail lines. Other routes stay one line.
  List<String> get _summaryParts {
    if (_trainRouteLegs.isEmpty) return [_routeSummary];
    final parts = _routeSummary
        .split(' · ')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    return parts.isEmpty ? [_routeSummary] : parts;
  }

  // Arrival time, time left and distance left, for the quiet navigation bar.
  Widget _buildNavStats(TripProgress progress) {
    Widget stat(String value, String label) => Expanded(
      child: Column(
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
          ),
          Text(
            label,
            style: const TextStyle(fontSize: 12, color: AppColors.muted),
          ),
        ],
      ),
    );

    return Row(
      children: [
        stat(RouteService.formatTime(progress.arrival), 'arrival'),
        stat(RouteService.formatDuration(progress.remainingSeconds), 'left'),
        stat(RouteService.formatDistance(progress.remainingMeters), 'to go'),
      ],
    );
  }

  // Sits right above whichever bottom card is showing, so it moves with it.
  Widget _locationButton() {
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.only(right: 12, bottom: 10),
        child: Material(
          elevation: 4,
          shape: const CircleBorder(),
          color: Theme.of(context).colorScheme.surface,
          child: SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              tooltip: 'Center on current location',
              color: AppColors.blue,
              onPressed: () {
                // While navigating, re-center the follow view instead of
                // resetting the start field and zooming out.
                final location = _currentLocation;
                if (_isNavigating && location != null) {
                  _followRider(location);
                } else {
                  _useCurrentLocation();
                }
              },
              icon: const Icon(Icons.my_location),
            ),
          ),
        ),
      ),
    );
  }

  IconData _turnIcon(String text) {
    final t = text.toLowerCase();
    if (t.contains('u-turn')) return Icons.u_turn_left;
    if (t.contains('roundabout')) return Icons.roundabout_right;
    if (t.contains('sharp left')) return Icons.turn_sharp_left;
    if (t.contains('sharp right')) return Icons.turn_sharp_right;
    if (t.contains('slight left')) return Icons.turn_slight_left;
    if (t.contains('slight right')) return Icons.turn_slight_right;
    if (t.contains('left')) return Icons.turn_left;
    if (t.contains('right')) return Icons.turn_right;
    if (t.contains('arrive') || t.contains('destination')) return Icons.flag;
    return Icons.straight;
  }

  Widget _buildNavigationBanner(
    RouteInstruction instruction,
    double? distanceToNextStep,
  ) {
    final distance = distanceToNextStep ?? instruction.distanceMeters;
    return Material(
      elevation: 8,
      shadowColor: Colors.black54,
      color: AppColors.blue,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Row(
          children: [
            Icon(_turnIcon(instruction.text), color: Colors.white, size: 48),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    RouteService.formatDistance(distance),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    instruction.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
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

  Widget _buildSuggestionList(
    List<PlaceSuggestion> suggestions, {
    required bool isOrigin,
  }) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 220),
      child: ListView.separated(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemCount: suggestions.length,
        separatorBuilder: (_, _) => const Divider(height: 1, indent: 38),
        itemBuilder: (context, index) {
          final suggestion = suggestions[index];
          return ListTile(
            dense: true,
            leading: Icon(
              suggestion.category == 'Train station'
                  ? Icons.train_outlined
                  : suggestion.category == 'Ferry terminal'
                  ? Icons.directions_boat_outlined
                  : Icons.place_outlined,
              size: 20,
            ),
            title: Text(
              suggestion.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: suggestion.detail.isEmpty
                ? null
                : Text(
                    suggestion.detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
            onTap: () => _selectPlace(suggestion, isOrigin: isOrigin),
          );
        },
      ),
    );
  }
}

class PlaceSuggestion {
  final String label;
  final String detail;
  final String category;
  final LatLng point;

  const PlaceSuggestion({
    required this.label,
    required this.detail,
    required this.category,
    required this.point,
  });
}

// Handles place search and converts Photon results into app locations.
class PlaceService {
  static Uri searchUri(String query, {LatLng? near}) {
    return Uri.https('photon.komoot.io', '/api/', {
      'q': query,
      'limit': '8',
      if (near != null) 'lat': near.latitude.toString(),
      if (near != null) 'lon': near.longitude.toString(),
    });
  }

  // Calls Photon and turns the response into place suggestions.
  static Future<List<PlaceSuggestion>> searchLocations(
    String query, {
    LatLng? near,
  }) async {
    final uri = searchUri(query, near: near);
    final response = await http.get(
      uri,
      headers: const {'User-Agent': 'BikeNav/1.0'},
    );
    if (response.statusCode != 200) {
      throw Exception('Place search is unavailable. Try again shortly.');
    }

    return parseSuggestions(jsonDecode(response.body) as Map<String, dynamic>);
  }

  // Reads Photon result fields and creates coordinates and labels for the UI.
  static List<PlaceSuggestion> parseSuggestions(Map<String, dynamic> body) {
    final features = body['features'] as List<dynamic>? ?? const [];
    return features.map((feature) {
      final item = feature as Map<String, dynamic>;
      final properties =
          item['properties'] as Map<String, dynamic>? ?? const {};
      final geometry = item['geometry'] as Map<String, dynamic>? ?? const {};
      final coordinates = geometry['coordinates'] as List<dynamic>;
      final name =
          (properties['name'] as String? ??
                  properties['street'] as String? ??
                  properties['city'] as String? ??
                  properties['locality'] as String? ??
                  'Place')
              .trim();
      final details = [
        if (properties['street'] is String && properties['street'] != name)
          properties['street'] as String,
        if (properties['city'] is String) properties['city'] as String,
        if (properties['state'] is String) properties['state'] as String,
        if (properties['country'] is String) properties['country'] as String,
      ];
      final osmKey = properties['osm_key'] as String? ?? '';
      final osmValue = properties['osm_value'] as String? ?? '';
      final category =
          osmKey == 'railway' &&
              (osmValue == 'station' ||
                  osmValue == 'halt' ||
                  osmValue == 'tram_stop')
          ? 'Train station'
          : osmValue == 'ferry_terminal'
          ? 'Ferry terminal'
          : (properties['type'] as String? ?? 'Place');

      return PlaceSuggestion(
        label: name,
        detail: [
          ...details,
          category == 'Place' ? null : category,
        ].whereType<String>().join(', '),
        category: category,
        point: LatLng(
          (coordinates[1] as num).toDouble(),
          (coordinates[0] as num).toDouble(),
        ),
      );
    }).toList();
  }

  static Future<LatLng> findLocation(String query, {LatLng? near}) async {
    final results = await searchLocations(query, near: near);
    if (results.isEmpty) {
      throw Exception(
        'Could not find "$query". Try a nearby street or landmark.',
      );
    }
    return results.first.point;
  }
}

// Builds bike routes and compares them with verified community paths or MTA trips.
class RouteService {
  // Sends one bike-routing request to Valhalla and parses its response.
  static Future<RouteResult> fetchBikeRoute({
    required LatLng start,
    required LatLng end,
    bool avoidFerries = false,
    RoutePreferences preferences = const RoutePreferences(),
  }) async {
    final response = await http.post(
      Uri.https('valhalla1.openstreetmap.de', '/route'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(
        requestBody(
          start: start,
          end: end,
          avoidFerries: avoidFerries,
          preferences: preferences,
        ),
      ),
    );
    if (response.statusCode != 200) {
      throw Exception('Bike route request failed (${response.statusCode}).');
    }

    return parseValhallaResponse(
      jsonDecode(response.body) as Map<String, dynamic>,
      avoidFerries: avoidFerries,
    );
  }

  // At most this many community paths are tried per trip, to keep the
  // number of requests to the routing server small. With Shortest on a few
  // more are tried, since a shorter path may rank lower on the rough estimate.
  static const int maxCommunityCandidates = 2;
  static const int maxShortestCandidates = 4;

  // True when route a beats route b for what the rider asked for:
  // distance with Shortest on, otherwise travel time.
  static bool isBetter(
    RouteResult a,
    RouteResult b,
    RoutePreferences preferences,
  ) => preferences.shortest
      ? a.distanceMeters < b.distanceMeters
      : a.durationSeconds < b.durationSeconds;

  // Returns the route line starting at the rider's closest point on it.
  // Progress never moves backward, and distant GPS fixes do not trim the line.
  static ({List<List<LatLng>> segments, double progressMeters})
  trimPassedRouteSegments({
    required List<List<LatLng>> segments,
    required LatLng location,
    required double previousProgressMeters,
    double maxDistanceMeters = 50,
  }) {
    var closestDistance = double.infinity;
    var closestProgress = previousProgressMeters;
    var closestSegmentIndex = -1;
    var closestEdgeIndex = -1;
    var closestFraction = 0.0;
    var closestPoint = location;
    var cumulativeMeters = 0.0;
    const distance = Distance();

    for (var segmentIndex = 0; segmentIndex < segments.length; segmentIndex++) {
      final segment = segments[segmentIndex];
      if (segment.isEmpty) continue;
      if (segment.length == 1) {
        final progress = cumulativeMeters;
        final meters = distance.as(LengthUnit.Meter, location, segment.first);
        if (progress + 0.2 >= previousProgressMeters &&
            meters < closestDistance) {
          closestDistance = meters;
          closestProgress = progress;
          closestSegmentIndex = segmentIndex;
          closestEdgeIndex = -1;
          closestFraction = 0;
          closestPoint = segment.first;
        }
        continue;
      }

      for (var edgeIndex = 0; edgeIndex < segment.length - 1; edgeIndex++) {
        final start = segment[edgeIndex];
        final end = segment[edgeIndex + 1];
        final latitudeRadians =
            (location.latitude + start.latitude + end.latitude) * math.pi / 540;
        final longitudeScale = 111320 * math.cos(latitudeRadians);
        final deltaX = (end.longitude - start.longitude) * longitudeScale;
        final deltaY = (end.latitude - start.latitude) * 111320;
        final relativeX =
            (location.longitude - start.longitude) * longitudeScale;
        final relativeY = (location.latitude - start.latitude) * 111320;
        final lengthSquared = deltaX * deltaX + deltaY * deltaY;
        final fraction = lengthSquared == 0
            ? 0.0
            : ((relativeX * deltaX + relativeY * deltaY) / lengthSquared).clamp(
                0.0,
                1.0,
              );
        final projected = LatLng(
          start.latitude + (end.latitude - start.latitude) * fraction,
          start.longitude + (end.longitude - start.longitude) * fraction,
        );
        final edgeLength = distance.as(LengthUnit.Meter, start, end);
        final progress = cumulativeMeters + edgeLength * fraction;
        final meters = distance.as(LengthUnit.Meter, location, projected);

        if (progress + 0.2 >= previousProgressMeters &&
            (meters < closestDistance - 0.2 ||
                ((meters - closestDistance).abs() <= 0.2 &&
                    progress > closestProgress))) {
          closestDistance = meters;
          closestProgress = progress;
          closestSegmentIndex = segmentIndex;
          closestEdgeIndex = edgeIndex;
          closestFraction = fraction;
          closestPoint = projected;
        }
        cumulativeMeters += edgeLength;
      }
    }

    if (closestSegmentIndex < 0 || closestDistance > maxDistanceMeters) {
      return (
        segments: _segmentsFromProgress(segments, previousProgressMeters),
        progressMeters: previousProgressMeters,
      );
    }

    final remaining = <List<LatLng>>[];
    for (
      var segmentIndex = closestSegmentIndex;
      segmentIndex < segments.length;
      segmentIndex++
    ) {
      if (segments[segmentIndex].isEmpty) continue;
      if (segmentIndex != closestSegmentIndex) {
        remaining.add(segments[segmentIndex]);
        continue;
      }

      final nextPointIndex = closestEdgeIndex < 0
          ? segments[segmentIndex].length
          : closestEdgeIndex + (closestFraction >= 1 - 1e-9 ? 2 : 1);
      remaining.add([
        closestPoint,
        ...segments[segmentIndex].skip(nextPointIndex),
      ]);
    }
    return (segments: remaining, progressMeters: closestProgress);
  }

  static List<List<LatLng>> _segmentsFromProgress(
    List<List<LatLng>> segments,
    double progressMeters,
  ) {
    if (progressMeters <= 0) return segments;
    var cumulativeMeters = 0.0;
    const distance = Distance();

    for (var segmentIndex = 0; segmentIndex < segments.length; segmentIndex++) {
      final segment = segments[segmentIndex];
      if (segment.isEmpty) continue;
      if (segment.length == 1) {
        if (cumulativeMeters >= progressMeters) {
          return [segment, ...segments.skip(segmentIndex + 1)];
        }
        continue;
      }

      for (var edgeIndex = 0; edgeIndex < segment.length - 1; edgeIndex++) {
        final start = segment[edgeIndex];
        final end = segment[edgeIndex + 1];
        final edgeLength = distance.as(LengthUnit.Meter, start, end);
        if (cumulativeMeters + edgeLength >= progressMeters) {
          final fraction = edgeLength == 0
              ? 0.0
              : ((progressMeters - cumulativeMeters) / edgeLength).clamp(
                  0.0,
                  1.0,
                );
          final point = LatLng(
            start.latitude + (end.latitude - start.latitude) * fraction,
            start.longitude + (end.longitude - start.longitude) * fraction,
          );
          final nextPointIndex = fraction >= 1 ? edgeIndex + 2 : edgeIndex + 1;
          return [
            [point, ...segment.skip(nextPointIndex)],
            ...segments.skip(segmentIndex + 1).where((next) => next.isNotEmpty),
          ];
        }
        cumulativeMeters += edgeLength;
      }
    }

    return const [];
  }

  // With trains on: keeps the train trip only when it beats riding the whole
  // way (less riding with Shortest on, otherwise sooner arrival). Otherwise
  // returns the bike-only route and a notice saying why. A tie keeps the
  // bike route, the simpler trip.
  // When the bike-only route could not be planned, the train trip is kept.
  static ({RouteResult route, String? notice}) chooseTripRoute({
    required RouteResult? bikeRoute,
    RouteResult? trainRoute,
    required RoutePreferences preferences,
  }) {
    if (bikeRoute == null) {
      if (trainRoute == null) {
        throw ArgumentError('A bike or train route is needed.');
      }
      return (route: trainRoute, notice: null);
    }
    if (trainRoute != null && isBetter(trainRoute, bikeRoute, preferences)) {
      return (route: trainRoute, notice: null);
    }
    final kind = preferences.shortest ? 'shortest' : 'fastest';
    final reason = trainRoute == null
        ? 'No train route exists for this trip.'
        : 'No train route is ${preferences.shortest ? 'shorter' : 'faster'} '
              'than riding all the way.';
    return (
      route: bikeRoute,
      notice: '$reason Showing the $kind bike route without a train.',
    );
  }

  static const String shortestFerryNotice =
      "Shortest can't avoid ferries on this trip. "
      'Showing a ferry-free route instead.';

  // Plans a bike route, going via a verified community path when that is
  // better for the rider's choice: shorter with Shortest on, otherwise
  // faster. Falls back to the normal route otherwise.
  //
  // Valhalla's Shortest ranks by distance alone and ignores the ferry
  // setting, so with both on it can take a ferry even when a ferry-free
  // route exists. The trip is then planned again without Shortest.
  static Future<RouteResult> planBikeRoute({
    required LatLng start,
    required LatLng end,
    bool avoidFerries = false,
    RoutePreferences preferences = const RoutePreferences(),
    List<CommunityPath>? communityPaths,
  }) async {
    final RouteResult baseline;
    try {
      baseline = await fetchBikeRoute(
        start: start,
        end: end,
        avoidFerries: avoidFerries,
        preferences: preferences,
      );
    } on FerryRouteException {
      if (!avoidFerries || !preferences.shortest) rethrow;
      final ferryFree = await planBikeRoute(
        start: start,
        end: end,
        avoidFerries: avoidFerries,
        preferences: preferences.withoutShortest(),
        communityPaths: communityPaths,
      );
      return ferryFree.withNotice(shortestFerryNotice);
    }

    List<PathCandidate> candidates;
    try {
      candidates = PathService.candidatesFor(
        start: start,
        end: end,
        baselineMeters: baseline.distanceMeters,
        paths: communityPaths ?? await PathService.loadVerifiedPaths(),
      );
    } catch (_) {
      return baseline;
    }

    var best = baseline;
    final limit = preferences.shortest
        ? maxShortestCandidates
        : maxCommunityCandidates;
    for (final candidate in candidates.take(limit)) {
      try {
        final stitched = await stitchCommunityPath(
          start: start,
          end: end,
          candidate: candidate,
          avoidFerries: avoidFerries,
          preferences: preferences,
        );
        if (isBetter(stitched, best, preferences)) best = stitched;
      } catch (_) {
        // This path could not be connected. Keep the best route so far.
      }
    }
    return best;
  }

  // Uses MTA route patterns to find an estimated subway itinerary between
  // nearby stations, with bicycle routes to and from those stations.
  static Future<RouteResult> planBikeTrainRoute({
    required LatLng start,
    required LatLng end,
    required MtaSubwayData mtaData,
    required MtaStation boardingStation,
    required MtaStation exitStation,
    bool avoidFerries = false,
    RoutePreferences preferences = const RoutePreferences(),
  }) async {
    final toBoarding = await planBikeRoute(
      start: start,
      end: boardingStation.point,
      avoidFerries: avoidFerries,
      preferences: preferences,
    );
    final fromExit = await planBikeRoute(
      start: exitStation.point,
      end: end,
      avoidFerries: avoidFerries,
      preferences: preferences,
    );

    var boardingDirections = toBoarding.directions;
    if (boardingDirections.length > 1 &&
        boardingDirections.last.distanceMeters == 0) {
      boardingDirections = boardingDirections.sublist(
        0,
        boardingDirections.length - 1,
      );
    }
    final bikeDistance = toBoarding.distanceMeters + fromExit.distanceMeters;
    final trainJourney = mtaData.findJourney(
      startStationId: boardingStation.id,
      endStationId: exitStation.id,
      after: DateTime.now().add(
        Duration(seconds: toBoarding.durationSeconds.ceil()),
      ),
    );
    if (trainJourney == null || trainJourney.isEmpty) {
      throw Exception(
        'No MTA subway route was found between '
        '${boardingStation.name} and ${exitStation.name}.',
      );
    }

    final stationsById = {
      for (final station in mtaData.stations) station.id: station,
    };
    final trainStations = <MtaStation>[];
    final includedStationIds = <String>{};
    for (final leg in trainJourney) {
      for (final stationId in [leg.fromStationId, leg.toStationId]) {
        final station = stationsById[stationId];
        if (station != null && includedStationIds.add(stationId)) {
          trainStations.add(station);
        }
      }
    }
    final journeyDirections = <RouteInstruction>[];
    for (final leg in trainJourney) {
      final from = stationsById[leg.fromStationId];
      final to = stationsById[leg.toStationId];
      journeyDirections.add(
        RouteInstruction(
          text:
              'Take the ${leg.route} train from ${leg.fromStation} to '
              '${leg.toStation}. About '
              '${leg.arrival.difference(leg.departure).inMinutes} min; '
              'check live arrivals.',
          distanceMeters: 0,
          beginLocation: from?.point,
          endLocation: to?.point,
          trainLeg: leg,
        ),
      );
    }
    final tripSummary = TrainTripSummary.build(
      now: DateTime.now(),
      legs: trainJourney,
      bikeToStationSeconds: toBoarding.durationSeconds,
      bikeFromStationSeconds: fromExit.durationSeconds,
      bikeDistanceText: formatDistance(bikeDistance),
      boardingName: boardingStation.name,
      exitName: exitStation.name,
    );

    return RouteResult(
      points: [...toBoarding.points, ...fromExit.points],
      segments: [toBoarding.points, fromExit.points],
      trainLegs: trainJourney,
      trainStations: trainStations,
      summary: tripSummary.text,
      directions: [
        ...boardingDirections,
        ...journeyDirections,
        ...fromExit.directions,
      ],
      distanceMeters: bikeDistance,
      durationSeconds: tripSummary.totalSeconds,
      arrival: tripSummary.arrival,
      notice: toBoarding.notice ?? fromExit.notice,
    );
  }

  static String formatTime(DateTime time) {
    final hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
    return '$hour:${time.minute.toString().padLeft(2, '0')} '
        '${time.hour < 12 ? 'AM' : 'PM'}';
  }

  // Builds start -> path entry -> recorded path -> path exit -> end.
  static Future<RouteResult> stitchCommunityPath({
    required LatLng start,
    required LatLng end,
    required PathCandidate candidate,
    bool avoidFerries = false,
    RoutePreferences preferences = const RoutePreferences(),
  }) async {
    final entry = candidate.entry;
    final exit = candidate.exit;
    final path = candidate.path;

    // Skip a leg when the trip already starts or ends on the path.
    final head = PathService.metersBetween(start, entry) > 20
        ? await fetchBikeRoute(
            start: start,
            end: entry,
            avoidFerries: avoidFerries,
            preferences: preferences,
          )
        : null;
    final tail = PathService.metersBetween(exit, end) > 20
        ? await fetchBikeRoute(
            start: exit,
            end: end,
            avoidFerries: avoidFerries,
            preferences: preferences,
          )
        : null;

    final pathSeconds = path.durationSeconds > 0
        ? path.durationSeconds
        : path.lengthMeters / PathService.fallbackMetersPerSecond;
    final distanceMeters =
        (head?.distanceMeters ?? 0) +
        path.lengthMeters +
        (tail?.distanceMeters ?? 0);
    final durationSeconds =
        (head?.durationSeconds ?? 0) +
        pathSeconds +
        (tail?.durationSeconds ?? 0);

    // The first leg ends with an "arrived" step that is not the real arrival.
    var headDirections = head?.directions ?? const <RouteInstruction>[];
    if (headDirections.length > 1 && headDirections.last.distanceMeters == 0) {
      headDirections = headDirections.sublist(0, headDirections.length - 1);
    }

    return RouteResult(
      points: [...?head?.points, ...candidate.points, ...?tail?.points],
      summary:
          '${formatDistance(distanceMeters)} · about ${formatDuration(durationSeconds)} · via community path',
      directions: [
        ...headDirections,
        RouteInstruction(
          text: 'Follow community path: ${candidate.label}',
          distanceMeters: path.lengthMeters,
          beginLocation: entry,
          endLocation: exit,
        ),
        ...?tail?.directions,
      ],
      distanceMeters: distanceMeters,
      durationSeconds: durationSeconds,
    );
  }

  // Builds the Valhalla request using the rider's bike and route settings.
  static Map<String, dynamic> requestBody({
    required LatLng start,
    required LatLng end,
    required bool avoidFerries,
    RoutePreferences preferences = const RoutePreferences(),
  }) {
    return {
      'locations': [
        {'lat': start.latitude, 'lon': start.longitude},
        {'lat': end.latitude, 'lon': end.longitude},
      ],
      'costing': 'bicycle',
      // Always sent so the rider's bike and route choices reach Valhalla.
      // With no profile and no choices this is just Valhalla's defaults.
      'costing_options': {
        'bicycle': preferences.toCostingOptions(avoidFerries: avoidFerries),
      },
      'units': 'kilometers',
      'shape_format': 'polyline6',
    };
  }

  // Converts Valhalla's route response into points and turn instructions.
  static RouteResult parseValhallaResponse(
    Map<String, dynamic> body, {
    bool avoidFerries = false,
  }) {
    final trip = body['trip'] as Map<String, dynamic>? ?? const {};
    final summary = trip['summary'] as Map<String, dynamic>? ?? const {};
    if (avoidFerries && summary['has_ferry'] == true) {
      throw const FerryRouteException();
    }
    final legs = trip['legs'] as List<dynamic>? ?? const [];
    if (legs.isEmpty) throw Exception('No bike route was returned.');

    final points = <LatLng>[];
    final directions = <RouteInstruction>[];
    for (final leg in legs) {
      final legMap = leg as Map<String, dynamic>;
      final shape = legMap['shape'] as String? ?? '';
      final coordinates = decodePolyline(shape, accuracyExponent: 6);
      final legPoints = coordinates
          .map(
            (coordinate) =>
                LatLng(coordinate[0].toDouble(), coordinate[1].toDouble()),
          )
          .toList();
      points.addAll(points.isEmpty ? legPoints : legPoints.skip(1));

      LatLng? shapePoint(int? index) {
        if (index == null || index < 0 || index >= legPoints.length) {
          return null;
        }
        return legPoints[index];
      }

      final maneuvers = legMap['maneuvers'] as List<dynamic>? ?? const [];
      for (final item in maneuvers) {
        final maneuver = item as Map<String, dynamic>;
        final beginShapeIndex = maneuver['begin_shape_index'] as int?;
        final endShapeIndex = maneuver['end_shape_index'] as int?;
        directions.add(
          RouteInstruction(
            text:
                maneuver['instruction'] as String? ??
                'Continue along the route',
            distanceMeters: (maneuver['length'] as num? ?? 0).toDouble() * 1000,
            beginLocation: shapePoint(beginShapeIndex),
            endLocation: shapePoint(endShapeIndex),
          ),
        );
      }
    }

    if (directions.isEmpty) {
      directions.add(
        const RouteInstruction(
          text: 'Follow the highlighted bike route to your destination.',
          distanceMeters: 0,
        ),
      );
    }

    final distanceMeters = (summary['length'] as num? ?? 0).toDouble() * 1000;
    final durationSeconds = (summary['time'] as num? ?? 0).toDouble();
    return RouteResult(
      points: points,
      summary:
          '${formatDistance(distanceMeters)} · about ${formatDuration(durationSeconds)}',
      directions: directions,
      distanceMeters: distanceMeters,
      durationSeconds: durationSeconds,
    );
  }

  static String formatDistance(double meters) => formatMiles(meters);

  static String formatDuration(double seconds) {
    final minutes = (seconds / 60).round();
    if (minutes < 60) return '$minutes min';
    final hours = minutes ~/ 60;
    final remainingMinutes = minutes % 60;
    return remainingMinutes == 0
        ? '$hours hr'
        : '$hours hr $remainingMinutes min';
  }
}

class RouteInstruction {
  final String text;
  final double distanceMeters;
  final LatLng? beginLocation;
  final LatLng? endLocation;

  /// Set when this step is a train ride, so the UI can show its stops.
  final MtaTrainLeg? trainLeg;

  const RouteInstruction({
    required this.text,
    required this.distanceMeters,
    this.beginLocation,
    this.endLocation,
    this.trainLeg,
  });
}

class RouteResult {
  final List<LatLng> points;
  final List<List<LatLng>> segments;
  final List<MtaTrainLeg> trainLegs;
  final List<MtaStation> trainStations;
  final String summary;
  final List<RouteInstruction> directions;
  final double distanceMeters;
  final double durationSeconds;

  /// Scheduled arrival at the destination, for trips that use a train.
  final DateTime? arrival;

  const RouteResult({
    required this.points,
    required this.summary,
    required this.directions,
    required this.distanceMeters,
    required this.durationSeconds,
    this.segments = const [],
    this.trainLegs = const [],
    this.trainStations = const [],
    this.notice,
    this.arrival,
  });

  /// A note for the rider about how this route was chosen, if any.
  final String? notice;

  RouteResult withNotice(String? notice) => RouteResult(
    points: points,
    summary: summary,
    directions: directions,
    distanceMeters: distanceMeters,
    durationSeconds: durationSeconds,
    segments: segments,
    trainLegs: trainLegs,
    trainStations: trainStations,
    notice: notice,
    arrival: arrival,
  );
}

// Valhalla returned a route that uses a ferry while ferries are avoided.
class FerryRouteException implements Exception {
  const FerryRouteException();

  static const String message =
      'No ferry-free bike route is available for this trip.';

  @override
  String toString() => message;
}
