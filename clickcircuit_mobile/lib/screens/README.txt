ClickCircuit Flutter replacement files

Replace the matching files in your Flutter project's lib/screens/ folder (or the equivalent folder where these files currently live). Keep the filenames exactly as shown.

Included:
- creditors_screen.dart: CreditorsScreen list/accounts page. This matches the ShopOwnerDashboard import and constructor.
- login_screen.dart: LoginScreen from the uploaded version.
- shop_owner_dashboard.dart: ShopOwnerDashboard from the uploaded version.

Important source-name note: the uploaded file named creditors_screen(3).dart actually declares CreditorDetailsScreen and imports both creditors_api.dart and platform_admin_api.dart. It is a creditor-detail screen, not the CreditorsScreen list page that ShopOwnerDashboard opens. It has therefore NOT been placed over creditors_screen.dart, because doing so would break the existing class/import contract. Keep it as creditor_details_screen.dart only if that is where your app uses it.

After replacing, run `flutter analyze` from the Flutter project root and resolve/report any errors before running the app. These files were checked for matching class/import contracts, but this environment does not have the Flutter/Dart SDK available for a full compile.
