import 'package:material_ui/material_ui.dart';

import '../design/denge_theme.dart';
import '../multiplayer/models/room_models.dart';

/// Rol rengi (Aşama 4.2: tek kaynak tasarım belirteçleri): X camgöbeği,
/// Y turuncu. Lobi ve oyun ekranı ortak kullanır.
Color roleColor(PlayerRole role) => role == PlayerRole.x ? DengeColors.playerX : DengeColors.playerY;
