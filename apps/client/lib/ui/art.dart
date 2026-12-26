import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

// The original 家有 mark and illustration from the design prototype.
Widget brandMark(double size) => SvgPicture.string(
  _mark,
  width: size,
  height: size,
  excludeFromSemantics: true,
);
Widget sleepingCat(double width) =>
    SvgPicture.string(_cat, width: width, excludeFromSemantics: true);

const _mark =
    '''<svg viewBox="0 0 36 36" width="33" height="33" aria-hidden="true"><path fill="#30594a" d="M2 15Q2 13 5 11L15 3Q18 1 21 3L32 12Q34 14 34 17V29Q34 34 29 34H7Q2 34 2 29Z"/><path fill="#f9f4e6" d="M9 17l9-4 9 4v10H9Z"/><path stroke="#30594a" stroke-width="1.8" fill="none" d="M8 17l10 4 10-4m-10 4v7"/><circle cx="28.5" cy="6" r="3.8" fill="#e6975d"/></svg>''';
const _cat = '''
<svg class="drawing" width="226" height="105" viewBox="0 0 226 105" aria-hidden="true" fill="none">
 <ellipse cx="112" cy="95" rx="100" ry="4.3" fill="#eae3d5"/>
 <g stroke-width="1.9" stroke="#405649" stroke-linejoin="round" stroke-linecap="round">
  <!-- Potted olive -->
  <path d="M36 67Q39 30 21 13M34 39Q43 23 55 22M36 51Q25 38 16 38M36 54Q49 41 60 42"/>
  <g fill="#86a486"><path d="M30 29Q10 25 14 5Q32 12 30 29Z"/><path d="M42 29Q43 8 65 15Q62 29 42 29Z"/><path d="M35 49Q13 49 6 32Q26 29 35 49Z"/><path d="M44 47Q56 28 72 40Q62 52 44 47Z"/></g>
  <path d="M20 60H52L48 90Q36 95 24 90Z" fill="#d49367"/><path d="M17 59L54 58L54 65L17 66Z" fill="#f2b388"/><path d="M26 72L28 83" stroke="#ffdfbd" stroke-width="3"/>
  <!-- Linen box -->
  <path d="M74 58L176 56L171 91Q171 96 165 96H89Q82 96 81 90Z" fill="#b9ccad"/>
  <path d="M86 69l3 20M167 68l-2 21" stroke="#799373" stroke-dasharray="2 4"/>
  <path d="M68 56Q69 52 72 52H179Q183 52 183 55L182 64H69Z" fill="#99b298"/>
  <rect x="109" y="72" width="35" height="14" rx="3" fill="#fdf7ec"/><path d="M118 79h17"/>
  <!-- Sleeping cat -->
  <path d="M81 53Q74 49 78 38Q84 23 106 19Q136 12 155 38L158 53Z" fill="#ebaa6b"/>
  <path d="M94 23l5 7M102 20l4 8M113 19l1 7" stroke="#a76543" stroke-width="3.7"/>
  <path d="M124 36L126 15L139 24Q149 21 157 25L172 17L170 36C178 57 116 63 124 36Z" fill="#ffebd1"/>
  <path d="M125 32L126 15L139 24Q149 21 157 25L172 17L170 36" fill="#eda767"/>
  <path d="M127 31l1-12 10 7M158 27l12-7-1 12" fill="#dd8f66" stroke="none"/>
  <path d="M144 25l1 5M150 25v4M156 26l-1 4" stroke="#ac6644" stroke-width="2.5"/>
  <path d="M133 37q3 4 7 0M155 37q4 4 7 0M145 41l2 1 2-1M147 42q-1 4-4 2M147 42q1 4 4 2M130 41l-12-1M131 44l-11 2M164 41l12-2M164 44l11 1"/>
  <path d="M119 55q-5-10 6-10t9 10q-4 3-15 0ZM158 55q-2-10 8-10t7 10q-6 3-15 0Z" fill="#ffebd1"/>
  <path d="M91 47C61 39 74 84 55 81" stroke-width="14" stroke="#405649"/>
  <path d="M91 47C61 39 74 84 55 81" stroke-width="10" stroke="#ecaa6b"/>
  <path d="M70 59l8 3M68 69l7 3" stroke-width="3.2" stroke="#a76543"/>
  <path d="M59 81h-5" stroke="#ffebd1" stroke-width="9"/>
  <!-- Two small books -->
  <path d="M184 93l4-33 10 1-4 33Z" fill="#e49969"/><path d="M194 94l11-28 9 3-10 26Z" fill="#f0cd85"/><path d="M187 67l10 1M186 71l10 1M204 72l7 3"/>
  <path stroke="#d99253" stroke-width="2.3" d="M198 15l-5 7M208 26l-9 2M198 35l6 4M77 8v9M72 12h10"/>
 </g>
</svg>
''';
