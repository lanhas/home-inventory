import 'package:material_ui/material_ui.dart';

const ink = Color(0xFF222F29);
const muted = Color(0xFF637067);
const paper = Color(0xFFFDFCF9);
const pine = Color(0xFF2B5746);
const sage = Color(0xFFE3ECE3);
const mist = Color(0xFFF3F4EF);
const line = Color(0xFFE4E6DE);
const amber = Color(0xFFA3512B);
const cream = Color(0xFFFFF2E3);

const titleStyle = TextStyle(
  fontSize: 20,
  fontWeight: FontWeight.w600,
  color: ink,
);
const hintStyle = TextStyle(fontSize: 13, color: muted, height: 1.5);
const fieldStyle = TextStyle(fontSize: 15, color: ink);

ThemeData homeTheme() {
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(11),
    borderSide: const BorderSide(color: line),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(seedColor: pine).copyWith(
      primary: pine,
      onPrimary: Colors.white,
      onSurface: ink,
      surface: paper,
      surfaceContainerHighest: mist,
      outlineVariant: line,
      secondaryContainer: sage,
    ),
    fontFamilyFallback: const [
      'PingFang SC',
      'Microsoft YaHei UI',
      'Microsoft YaHei',
    ],
    scaffoldBackgroundColor: paper,
    dividerColor: line,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 14),
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(borderSide: const BorderSide(color: pine)),
      hintStyle: const TextStyle(fontSize: 14, color: Color(0xFF838C83)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 10),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        minimumSize: const Size(0, 44),
        side: const BorderSide(color: line),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: ink,
      behavior: SnackBarBehavior.floating,
    ),
  );
}

const categoryIcons = <String, IconData>{
  '衣橱': Icons.checkroom_outlined,
  '食品饮料': Icons.apple_outlined,
  '日用清洁': Icons.cleaning_services_outlined,
  '家用电器': Icons.local_laundry_service_outlined,
  '花草园艺': Icons.yard_outlined,
  '数码办公': Icons.headphones_outlined,
  '厨房餐具': Icons.restaurant_outlined,
  '家具家纺': Icons.chair_outlined,
  '个护美妆': Icons.spa_outlined,
  '医药健康': Icons.medical_services_outlined,
  '工具维修': Icons.handyman_outlined,
  '图书文娱': Icons.menu_book_outlined,
  '运动旅行': Icons.hiking_outlined,
  '母婴儿童': Icons.child_care_outlined,
  '宠物用品': Icons.pets_outlined,
  '证件资料': Icons.folder_copy_outlined,
  '其他物品': Icons.inventory_2_outlined,
};

IconData categoryIcon(String name) =>
    categoryIcons[name] ?? Icons.inventory_2_outlined;

class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.title,
    required this.children,
    this.footer,
    this.busy = false,
    this.width = 506,
  });

  final String title;
  final List<Widget> children;
  final Widget? footer;
  final bool busy;
  final double width;

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.sizeOf(context).width < 540 ? 18.0 : 26.0;
    // A landscape phone can have less than 150 dp above the keyboard.
    // Keep the whole sheet scrollable at that size, without moving field
    // state when the keyboard opens and closes.
    final short = MediaQuery.sizeOf(context).height < 520;
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    final panel = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: titleStyle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: '关闭',
              icon: const Icon(Icons.close, size: 20),
              onPressed: busy ? null : () => Navigator.of(context).pop(),
            ),
          ],
        ),
        if (short)
          body
        else
          Flexible(child: SingleChildScrollView(child: body)),
        if (footer != null) ...[const Divider(height: 20), footer!],
      ],
    );
    return PopScope(
      canPop: !busy,
      child: Dialog(
        backgroundColor: paper,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(23)),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: Padding(
            padding: EdgeInsets.fromLTRB(inset, 12, inset, 14),
            child: short ? SingleChildScrollView(child: panel) : panel,
          ),
        ),
      ),
    );
  }
}

class Captioned extends StatelessWidget {
  const Captioned(this.label, this.child, {super.key});
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 6),
        child,
      ],
    ),
  );
}

class WarningText extends StatelessWidget {
  const WarningText(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Text(text, style: const TextStyle(color: amber, fontSize: 13)),
    ),
  );
}
