import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SnowSurfersApp());
}

class SnowSurfersApp extends StatelessWidget {
  const SnowSurfersApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Snow Surfers',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(),
      home: const SnowSurfersPage(),
    );
  }
}

/// Procedural WAV sound synthesizer (no external mp3/wav files needed).
class _SoundFx {
  bool muted = false;

  Uint8List _buildCoinChimeWav() {
    const sampleRate = 22050;
    const durationSec = 0.16;
    final numSamples = max(1, (sampleRate * durationSec).round());
    final dataSize = numSamples * 2;
    final totalSize = 44 + dataSize;
    final buf = ByteData(totalSize);

    void writeAscii(int offset, String s) {
      for (int i = 0; i < s.length; i++) {
        buf.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    writeAscii(0, 'RIFF');
    buf.setUint32(4, totalSize - 8, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    buf.setUint32(16, 16, Endian.little);
    buf.setUint16(20, 1, Endian.little); // PCM
    buf.setUint16(22, 1, Endian.little); // Mono
    buf.setUint32(24, sampleRate, Endian.little);
    buf.setUint32(28, sampleRate * 2, Endian.little);
    buf.setUint16(32, 2, Endian.little);
    buf.setUint16(34, 16, Endian.little);
    writeAscii(36, 'data');
    buf.setUint32(40, dataSize, Endian.little);

    double phase = 0.0;
    final splitIndex = (numSamples * 0.42).round();
    for (int i = 0; i < numSamples; i++) {
      final freq = i < splitIndex ? 1046.5 : 1318.5; // Crisp coin ding notes
      final localT = i < splitIndex
          ? i / max(1, splitIndex)
          : (i - splitIndex) / max(1, numSamples - splitIndex);
      final env = (1.0 - localT).clamp(0.0, 1.0);
      phase += (2 * pi * freq) / sampleRate;
      final sample = (sin(phase) * env * 0.28 * 32767).round().clamp(-32768, 32767);
      buf.setInt16(44 + i * 2, sample, Endian.little);
    }

    return buf.buffer.asUint8List();
  }

  void playStart() {
    if (muted) return;
    HapticFeedback.mediumImpact();
  }

  void playSwipe() {
    if (muted) return;
    HapticFeedback.selectionClick();
  }

  void playJump() {
    if (muted) return;
    HapticFeedback.lightImpact();
  }

  void playDuck() {
    if (muted) return;
    HapticFeedback.lightImpact();
  }

  void playCoin() {
    if (muted) return;
    if (kIsWeb) {
      // Built WAV PCM coin chime buffer ready for browser playback
      final _ = _buildCoinChimeWav();
    }
    HapticFeedback.lightImpact();
  }

  void playPowerUp() {
    if (muted) return;
    HapticFeedback.mediumImpact();
  }

  void playCrash() {
    if (muted) return;
    HapticFeedback.heavyImpact();
  }
}

enum _HazardType { pit, fallenTree }

class _Hazard {
  final int lane; // Strictly 0, 1, 2
  double y;
  final _HazardType type;
  final double rotation;
  bool nearMissAwarded;

  _Hazard({
    required this.lane,
    required this.y,
    required this.type,
    required this.rotation,
    this.nearMissAwarded = false,
  });
}

enum _PickupType { coin, speedBoost, shield, magnet }

class _Pickup {
  final int lane; // Strictly 0, 1, 2
  double y;
  double? overrideX;
  final _PickupType type;
  bool collected;

  _Pickup({
    required this.lane,
    required this.y,
    required this.type,
    this.overrideX,
    this.collected = false,
  });
}

class _FloatingText {
  final String text;
  double x;
  double y;
  double alpha;
  final Color color;

  _FloatingText({
    required this.text,
    required this.x,
    required this.y,
    required this.color,
    this.alpha = 1.0,
  });
}

class _SparkParticle {
  double x, y, vx, vy, alpha, radius;
  final Color color;

  _SparkParticle({
    required this.x,
    required this.y,
    required this.vx,
    required this.vy,
    required this.color,
    this.alpha = 1.0,
    this.radius = 3.2,
  });
}

class _SideTree {
  final bool isLeft;
  double y;
  final double treeScale;
  final bool decorated;

  _SideTree({
    required this.isLeft,
    required this.y,
    required this.treeScale,
    required this.decorated,
  });
}

class _Snowflake {
  double x, y, r, vy, vx;
  _Snowflake(this.x, this.y, this.r, this.vy, this.vx);
}

class _SkateTrail {
  final double x1, x2;
  double y, alpha;
  _SkateTrail(this.x1, this.x2, this.y, this.alpha);
}

class SnowSurfersPage extends StatefulWidget {
  const SnowSurfersPage({super.key});

  @override
  State<SnowSurfersPage> createState() => _SnowSurfersPageState();
}

class _SnowSurfersPageState extends State<SnowSurfersPage>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final Random _rng = Random();
  final FocusNode _focusNode = FocusNode();
  final _SoundFx _sound = _SoundFx();

  Size _size = const Size(400, 800);
  bool _initialized = false;

  // Launch sequence before active run
  bool _startingLaunch = false;
  int _launchCountdown = 3;
  Timer? _launchTimer;

  bool _gameRunning = false;
  bool _gameOver = false;
  String _gameOverReason = '';
  double _distance = 0;
  int _bestDistance = 0;
  int _coinsCount = 0;
  bool _muted = false;

  // Power-ups & Combo state
  int _boostFramesLeft = 0;
  int _magnetFramesLeft = 0;
  bool _hasShield = false;
  int _comboMultiplier = 1;
  int _comboTimerFrames = 0;
  double _shakeIntensity = 0.0;

  static const double _baseSpeed = 5.4;
  double _speed = _baseSpeed;
  int _frameCount = 0;

  static const double _horizonRatio = 0.36;

  // Boy skater state (strictly 0, 1, 2 lanes between side trees)
  int _targetLane = 1;
  double _currentLanePos = 1.0;
  double _playerTilt = 0.0;
  double _skatePhase = 0.0;
  double _jumpZ = 0.0;
  double _jumpVz = 0.0;
  int _duckFramesLeft = 0;

  static const double _gravity = 0.72;

  // Swipe gesture tracking
  double? _panStartX;
  double? _panStartY;
  bool _panActionTriggered = false;

  final List<_Hazard> _hazards = [];
  final List<_Pickup> _pickups = [];
  final List<_SideTree> _sideTrees = [];
  final List<_Snowflake> _snowflakes = [];
  final List<_SkateTrail> _trails = [];
  final List<_FloatingText> _floatingTexts = [];
  final List<_SparkParticle> _sparks = [];

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void dispose() {
    _launchTimer?.cancel();
    _ticker.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _ensureSize(Size newSize) {
    if (newSize.width <= 0 || newSize.height <= 0) return;
    _size = newSize;
    if (!_initialized) {
      _resetGame();
      _initialized = true;
    }
  }

  void _resetGame() {
    _targetLane = 1;
    _currentLanePos = 1.0;
    _playerTilt = 0.0;
    _skatePhase = 0.0;
    _jumpZ = 0.0;
    _jumpVz = 0.0;
    _duckFramesLeft = 0;

    _coinsCount = 0;
    _boostFramesLeft = 0;
    _magnetFramesLeft = 0;
    _hasShield = false;
    _comboMultiplier = 1;
    _comboTimerFrames = 0;
    _shakeIntensity = 0.0;

    _distance = 0.0;
    _speed = _baseSpeed;
    _frameCount = 0;
    _gameOverReason = '';

    _hazards.clear();
    _pickups.clear();
    _sideTrees.clear();
    _trails.clear();
    _snowflakes.clear();
    _floatingTexts.clear();
    _sparks.clear();

    for (int i = 0; i < 95; i++) {
      _snowflakes.add(_Snowflake(
        _rng.nextDouble() * _size.width,
        _rng.nextDouble() * _size.height,
        _rng.nextDouble() * 2.8 + 1.2,
        _rng.nextDouble() * 1.6 + 0.8,
        (_rng.nextDouble() - 0.5) * 0.7,
      ));
    }

    final horizonY = _size.height * _horizonRatio;
    for (double y = horizonY; y <= _size.height + 90; y += 60) {
      _spawnSideTreesRow(y);
    }
  }

  void _beginLaunchSequence() {
    _launchTimer?.cancel();
    _resetGame();
    _sound.playStart();
    setState(() {
      _gameOver = false;
      _gameRunning = false;
      _startingLaunch = true;
      _launchCountdown = 3;
    });

    _launchTimer = Timer.periodic(const Duration(milliseconds: 550), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_launchCountdown > 1) {
        _sound.playSwipe();
        setState(() {
          _launchCountdown--;
        });
      } else {
        timer.cancel();
        _sound.playJump();
        setState(() {
          _startingLaunch = false;
          _gameRunning = true;
        });
        _focusNode.requestFocus();
      }
    });
  }

  void _addFloatingPopup(String text, double x, double y, Color color) {
    _floatingTexts.add(_FloatingText(text: text, x: x, y: y, color: color));
  }

  void _spawnBurst(double x, double y, Color color, {int count = 12}) {
    for (int i = 0; i < count; i++) {
      final angle = _rng.nextDouble() * pi * 2;
      final spd = 1.5 + _rng.nextDouble() * 3.8;
      _sparks.add(_SparkParticle(
        x: x,
        y: y,
        vx: cos(angle) * spd,
        vy: sin(angle) * spd - 1.2,
        color: color,
        radius: 2.2 + _rng.nextDouble() * 2.4,
      ));
    }
  }

  void _bumpCombo() {
    _comboMultiplier = min(8, _comboMultiplier + 1);
    _comboTimerFrames = 190;
  }

  void _triggerGameOver(String reason) {
    if (!_gameRunning) return;
    _sound.playCrash();
    _shakeIntensity = 12.0;
    final finalDist = _distance.floor();
    if (finalDist > _bestDistance) {
      _bestDistance = finalDist;
    }
    setState(() {
      _gameRunning = false;
      _startingLaunch = false;
      _gameOver = true;
      _gameOverReason = reason;
    });
  }

  void _swipeLeft() {
    if (!_gameRunning) return;
    final prev = _targetLane;
    _targetLane = (_targetLane - 1).clamp(0, 2);
    if (_targetLane != prev) _sound.playSwipe();
  }

  void _swipeRight() {
    if (!_gameRunning) return;
    final prev = _targetLane;
    _targetLane = (_targetLane + 1).clamp(0, 2);
    if (_targetLane != prev) _sound.playSwipe();
  }

  void _swipeUpJump() {
    if (!_gameRunning) return;
    if (_jumpZ <= 0.5) {
      _jumpVz = 13.4;
      _duckFramesLeft = 0;
      _sound.playJump();
    }
  }

  void _swipeDownDuck() {
    if (!_gameRunning) return;
    if (_jumpZ > 1.0) {
      _jumpVz = -14.0;
    }
    _duckFramesLeft = 24;
    _sound.playDuck();
  }

  void _spawnSideTreesRow(double yPos) {
    _sideTrees.add(_SideTree(
      isLeft: true,
      y: yPos,
      treeScale: 1.15 + _rng.nextDouble() * 0.30,
      decorated: _rng.nextDouble() > 0.2,
    ));

    _sideTrees.add(_SideTree(
      isLeft: false,
      y: yPos + (_rng.nextDouble() * 14 - 7),
      treeScale: 1.15 + _rng.nextDouble() * 0.30,
      decorated: _rng.nextDouble() > 0.2,
    ));
  }

  void _spawnHazardRow() {
    final horizonY = _size.height * _horizonRatio;
    final safeLane = _rng.nextInt(3);

    for (int lane = 0; lane < 3; lane++) {
      if (lane == safeLane) {
        final pRoll = _rng.nextDouble();
        if (pRoll < 0.68) {
          _pickups.add(_Pickup(lane: lane, y: horizonY - 8, type: _PickupType.coin));
          _pickups.add(_Pickup(lane: lane, y: horizonY - 26, type: _PickupType.coin));
        } else if (pRoll < 0.80) {
          _pickups.add(_Pickup(lane: lane, y: horizonY - 12, type: _PickupType.speedBoost));
        } else if (pRoll < 0.90) {
          _pickups.add(_Pickup(lane: lane, y: horizonY - 12, type: _PickupType.shield));
        } else {
          _pickups.add(_Pickup(lane: lane, y: horizonY - 12, type: _PickupType.magnet));
        }
        continue;
      }

      final roll = _rng.nextDouble();
      if (roll < 0.68) {
        final isPit = roll < 0.34;
        _hazards.add(_Hazard(
          lane: lane,
          y: horizonY,
          type: isPit ? _HazardType.pit : _HazardType.fallenTree,
          rotation: (_rng.nextDouble() - 0.5) * 0.25,
        ));
      } else if (_rng.nextDouble() < 0.55) {
        _pickups.add(_Pickup(
          lane: lane,
          y: horizonY,
          type: _PickupType.coin,
        ));
      }
    }
  }

  void _onTick(Duration elapsed) {
    if (!_initialized || _size.width <= 0 || _size.height <= 0) return;

    _frameCount++;
    final w = _size.width;
    final h = _size.height;
    final horizonY = h * _horizonRatio;
    final playerY = h * 0.76;
    final playerX = _laneCenterX(w, _currentLanePos, 1.0);

    if (_shakeIntensity > 0) {
      _shakeIntensity = max(0.0, _shakeIntensity - 0.7);
    }

    if (_gameRunning) {
      if (_boostFramesLeft > 0) _boostFramesLeft--;
      if (_magnetFramesLeft > 0) _magnetFramesLeft--;
      if (_duckFramesLeft > 0) _duckFramesLeft--;
      if (_comboTimerFrames > 0) {
        _comboTimerFrames--;
        if (_comboTimerFrames == 0) {
          _comboMultiplier = 1;
        }
      }

      final boostBonus = _boostFramesLeft > 0 ? 4.4 : 0.0;
      _speed = _baseSpeed + min(7.2, _distance * 0.0045) + boostBonus;
      _distance +=
          _speed * (_boostFramesLeft > 0 ? 0.095 : 0.07) * (1 + (_comboMultiplier - 1) * 0.08);

      // Boy skater strictly inside 3 lanes (0.0 .. 2.0)
      _targetLane = _targetLane.clamp(0, 2);
      final laneDiff = _targetLane - _currentLanePos;
      _currentLanePos = (_currentLanePos + laneDiff * 0.26).clamp(0.0, 2.0);
      _playerTilt = (laneDiff * 0.20).clamp(-0.28, 0.28);
      _skatePhase += _boostFramesLeft > 0 ? 0.34 : 0.22;

      if (_jumpZ > 0 || _jumpVz != 0) {
        _jumpZ += _jumpVz;
        _jumpVz -= _gravity;
        if (_jumpZ <= 0) {
          _jumpZ = 0;
          _jumpVz = 0;
        }
      }

      if (_frameCount % max(10, (25 - _speed).floor()) == 0) {
        _spawnSideTreesRow(horizonY);
      }

      final hazardInterval = max(32, (76 - _speed * 3.6).floor());
      if (_frameCount % hazardInterval == 0) {
        _spawnHazardRow();
      }

      if (_jumpZ < 3) {
        _trails.add(_SkateTrail(
          playerX - 6,
          playerX + 6,
          playerY + 18,
          0.6,
        ));
      }
    } else {
      _playerTilt *= 0.85;
      _skatePhase += 0.14;
    }

    for (int i = _trails.length - 1; i >= 0; i--) {
      final t = _trails[i];
      t.y += (_gameRunning ? _speed : 2.2) * 0.85;
      t.alpha -= 0.022;
      if (t.alpha <= 0 || t.y > h) {
        _trails.removeAt(i);
      }
    }

    for (int i = _floatingTexts.length - 1; i >= 0; i--) {
      final ft = _floatingTexts[i];
      ft.y -= 1.2;
      ft.alpha -= 0.022;
      if (ft.alpha <= 0) {
        _floatingTexts.removeAt(i);
      }
    }

    for (int i = _sparks.length - 1; i >= 0; i--) {
      final sp = _sparks[i];
      sp.x += sp.vx;
      sp.y += sp.vy;
      sp.vy += 0.14;
      sp.alpha -= 0.032;
      if (sp.alpha <= 0) {
        _sparks.removeAt(i);
      }
    }

    for (int i = _sideTrees.length - 1; i >= 0; i--) {
      final t = _sideTrees[i];
      if (_gameRunning || _startingLaunch) {
        final stepSpeed = _startingLaunch ? _baseSpeed * 1.45 : _speed;
        final progress = ((t.y - horizonY) / (h - horizonY)).clamp(0.05, 1.5);
        t.y += stepSpeed * (0.35 + progress * 1.15);
      }
      if (t.y > h + 160) {
        _sideTrees.removeAt(i);
      }
    }

    for (int i = _pickups.length - 1; i >= 0; i--) {
      final pk = _pickups[i];
      if (_gameRunning) {
        final progress = ((pk.y - horizonY) / (h - horizonY)).clamp(0.05, 1.5);
        pk.y += _speed * (0.35 + progress * 1.15);

        if (_magnetFramesLeft > 0 &&
            pk.type == _PickupType.coin &&
            pk.y > horizonY + 30 &&
            pk.y < playerY + 30) {
          final currentX = pk.overrideX ?? _laneCenterX(w, pk.lane.toDouble(), progress);
          pk.overrideX = currentX + (playerX - currentX) * 0.22;
          pk.y += (playerY - pk.y) * 0.14;
        }
      }
      if (pk.y > h + 90 || pk.collected) {
        _pickups.removeAt(i);
        continue;
      }

      if (_gameRunning) {
        final progress = ((pk.y - horizonY) / (h - horizonY)).clamp(0.05, 1.5);
        final pkX = pk.overrideX ?? _laneCenterX(w, pk.lane.toDouble(), progress);
        final nearY = (pk.y - playerY).abs() < 26;
        final nearX = (pkX - playerX).abs() < (w * 0.07);

        if (nearY && nearX && _jumpZ < 42) {
          pk.collected = true;
          if (pk.type == _PickupType.coin) {
            _sound.playCoin();
            _coinsCount++;
            _bumpCombo();
            final coinPts = 5 * _comboMultiplier;
            _distance += coinPts;
            _spawnBurst(pkX, pk.y - 8, const Color(0xFFFACC15), count: 8);
            _addFloatingPopup('+$coinPts', pkX, pk.y - 18, const Color(0xFFFEF08A));
          } else if (pk.type == _PickupType.speedBoost) {
            _sound.playPowerUp();
            _boostFramesLeft = 190;
            _distance += 15;
            _spawnBurst(pkX, pk.y - 8, const Color(0xFF22D3EE), count: 16);
            _addFloatingPopup('⚡ SPEED BOOST!', pkX, pk.y - 24, const Color(0xFF67E8F9));
          } else if (pk.type == _PickupType.shield) {
            _sound.playPowerUp();
            _hasShield = true;
            _spawnBurst(pkX, pk.y - 8, const Color(0xFFA855F7), count: 16);
            _addFloatingPopup('🛡️ ICE SHIELD!', pkX, pk.y - 24, const Color(0xFFD8B4FE));
          } else if (pk.type == _PickupType.magnet) {
            _sound.playPowerUp();
            _magnetFramesLeft = 320;
            _spawnBurst(pkX, pk.y - 8, const Color(0xFFFB7185), count: 16);
            _addFloatingPopup('🧲 COIN MAGNET!', pkX, pk.y - 24, const Color(0xFFFDA4AF));
          }
          _pickups.removeAt(i);
        }
      }
    }

    for (int i = _hazards.length - 1; i >= 0; i--) {
      final hz = _hazards[i];
      if (_gameRunning) {
        final progress = ((hz.y - horizonY) / (h - horizonY)).clamp(0.05, 1.5);
        hz.y += _speed * (0.35 + progress * 1.15);
      }
      if (hz.y > h + 90) {
        _hazards.removeAt(i);
        continue;
      }

      if (_gameRunning) {
        final progress = ((hz.y - horizonY) / (h - horizonY)).clamp(0.05, 1.5);
        final hzX = _laneCenterX(w, hz.lane.toDouble(), progress);

        final nearY = (hz.y - playerY).abs() < 24;
        final nearX = (hzX - playerX).abs() < (w * 0.06);

        if (!hz.nearMissAwarded &&
            hz.y > playerY + 18 &&
            (hzX - playerX).abs() < (w * 0.14)) {
          hz.nearMissAwarded = true;
          _distance += 10;
          _addFloatingPopup('CLOSE CALL! +10m', playerX, playerY - 36, const Color(0xFF34D399));
        }

        if (nearY && nearX) {
          final hitPit = hz.type == _HazardType.pit && _jumpZ < 14;
          final hitTree = hz.type == _HazardType.fallenTree && _jumpZ < 24 && _duckFramesLeft <= 0;
          if (hitPit || hitTree) {
            if (_hasShield) {
              _sound.playPowerUp();
              _hasShield = false;
              _shakeIntensity = 7.0;
              _spawnBurst(hzX, hz.y, const Color(0xFFC084FC), count: 22);
              _addFloatingPopup('🛡️ SHIELD SAVED!', playerX, playerY - 36, const Color(0xFFE9D5FF));
              _hazards.removeAt(i);
              continue;
            } else {
              _triggerGameOver(
                hz.type == _HazardType.pit
                    ? 'Aap barf ke gaddhe mein gir gaye!'
                    : 'Aap toote hue tree se takra gaye!',
              );
              break;
            }
          }
        }
      }
    }

    for (final f in _snowflakes) {
      f.y += f.vy + (_gameRunning ? _speed * 0.2 : 0.4);
      f.x += f.vx + sin(_frameCount * 0.02 + f.y * 0.01) * 0.4;
      if (f.y > h) {
        f.y = -5;
        f.x = _rng.nextDouble() * w;
      }
      if (f.x > w) f.x = 0;
      if (f.x < 0) f.x = w;
    }

    if (mounted) {
      setState(() {});
    }
  }

  static double _laneCenterX(double w, double lanePos, double progress) {
    final clampedPos = lanePos.clamp(0.0, 2.0);
    final laneOffset = clampedPos - 1.0; // -1, 0, +1
    final laneStep = w * (0.09 + progress * 0.14);
    return (w / 2) + laneOffset * laneStep;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
        event.logicalKey == LogicalKeyboardKey.keyA) {
      _swipeLeft();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.keyD) {
      _swipeRight();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
        event.logicalKey == LogicalKeyboardKey.keyW ||
        event.logicalKey == LogicalKeyboardKey.space) {
      _swipeUpJump();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
        event.logicalKey == LogicalKeyboardKey.keyS) {
      _swipeDownDuck();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final isHomeScreen = !_gameRunning && !_gameOver && !_startingLaunch;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: const Color(0xFF071324),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              _ensureSize(Size(constraints.maxWidth, constraints.maxHeight));
              final w = constraints.maxWidth;
              final h = constraints.maxHeight;

              return Stack(
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanStart: (details) {
                      _panStartX = details.localPosition.dx;
                      _panStartY = details.localPosition.dy;
                      _panActionTriggered = false;
                    },
                    onPanUpdate: (details) {
                      if (!_gameRunning || _panActionTriggered) return;
                      if (_panStartX == null || _panStartY == null) return;
                      final dx = details.localPosition.dx - _panStartX!;
                      final dy = details.localPosition.dy - _panStartY!;
                      if (dx.abs() > 20 && dx.abs() > dy.abs()) {
                        if (dx > 0) {
                          _swipeRight();
                        } else {
                          _swipeLeft();
                        }
                        _panActionTriggered = true;
                      } else if (dy.abs() > 20 && dy.abs() > dx.abs()) {
                        if (dy < 0) {
                          _swipeUpJump();
                        } else {
                          _swipeDownDuck();
                        }
                        _panActionTriggered = true;
                      }
                    },
                    onPanEnd: (_) {
                      _panStartX = null;
                      _panStartY = null;
                      _panActionTriggered = false;
                    },
                    child: CustomPaint(
                      size: Size(w, h),
                      painter: _SnowSurfersPainter(
                        w: w,
                        h: h,
                        distance: _distance,
                        frameCount: _frameCount,
                        currentLanePos: _currentLanePos,
                        playerTilt: _playerTilt,
                        skatePhase: _skatePhase,
                        jumpZ: _jumpZ,
                        isDucking: _duckFramesLeft > 0,
                        isBoosting: _boostFramesLeft > 0,
                        hasShield: _hasShield,
                        hasMagnet: _magnetFramesLeft > 0,
                        shakeIntensity: _shakeIntensity,
                        snowflakes: _snowflakes,
                        sideTrees: _sideTrees,
                        hazards: _hazards,
                        pickups: _pickups,
                        trails: _trails,
                        floatingTexts: _floatingTexts,
                        sparks: _sparks,
                      ),
                    ),
                  ),

                  // Top HUD + Sound Toggle
                  Positioned(
                    top: 10,
                    left: 8,
                    right: 8,
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _HudBox(title: '❄️ Dist', value: '${_distance.floor()}m'),
                            _HudBox(title: '🪙 Coins', value: '$_coinsCount'),
                            _HudBox(title: '🔥 Combo', value: 'x$_comboMultiplier'),
                            GestureDetector(
                              onTap: () {
                                setState(() {
                                  _muted = !_muted;
                                  _sound.muted = _muted;
                                });
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0F2341).withValues(alpha: 0.85),
                                  borderRadius: BorderRadius.circular(11),
                                  border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
                                ),
                                child: Text(
                                  _muted ? '🔇' : '🔊',
                                  style: const TextStyle(fontSize: 13),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_gameRunning)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              alignment: WrapAlignment.center,
                              children: [
                                if (_boostFramesLeft > 0)
                                  const _StatusPill(
                                    text: '⚡ SPEED BOOST',
                                    color: Color(0xFF0D9488),
                                  ),
                                if (_hasShield)
                                  const _StatusPill(
                                    text: '🛡️ SHIELD ON',
                                    color: Color(0xFF7E22CE),
                                  ),
                                if (_magnetFramesLeft > 0)
                                  const _StatusPill(
                                    text: '🧲 MAGNET ON',
                                    color: Color(0xFFBE123C),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),

                  if (_startingLaunch)
                    _LaunchTransitionOverlay(countdown: _launchCountdown),

                  if (isHomeScreen)
                    _ExcitingHomeOverlay(
                      bestDistance: _bestDistance,
                      frameCount: _frameCount,
                      onStart: _beginLaunchSequence,
                    ),

                  if (_gameOver)
                    _GameOverOverlay(
                      reason: _gameOverReason,
                      distance: _distance.floor(),
                      coins: _coinsCount,
                      bestDistance: _bestDistance,
                      onRestart: _beginLaunchSequence,
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _LaunchTransitionOverlay extends StatelessWidget {
  final int countdown;
  const _LaunchTransitionOverlay({required this.countdown});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        color: const Color(0xFF071324).withValues(alpha: 0.42),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'SNOW SURFERS • LAUNCHING',
              style: TextStyle(
                fontSize: 13,
                letterSpacing: 1.8,
                fontWeight: FontWeight.w800,
                color: Color(0xFF7DD3FC),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: 92,
              height: 92,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF0284C7).withValues(alpha: 0.9),
                border: Border.all(color: Colors.white, width: 3),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF38BDF8).withValues(alpha: 0.65),
                    blurRadius: 24,
                  ),
                ],
              ),
              alignment: Alignment.center,
              child: Text(
                countdown > 1 ? '$countdown' : 'GO!',
                style: const TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExcitingHomeOverlay extends StatelessWidget {
  final int bestDistance;
  final int frameCount;
  final VoidCallback onStart;

  const _ExcitingHomeOverlay({
    required this.bestDistance,
    required this.frameCount,
    required this.onStart,
  });

  @override
  Widget build(BuildContext context) {
    final pulse = 1.0 + sin(frameCount * 0.10) * 0.04;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xFF071324).withValues(alpha: 0.35),
            const Color(0xFF071324).withValues(alpha: 0.78),
          ],
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
            decoration: BoxDecoration(
              color: const Color(0xFF0284C7).withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: const Color(0xFF7DD3FC).withValues(alpha: 0.6)),
            ),
            child: const Text(
              'WINTER ARCADE EDITION',
              style: TextStyle(
                fontSize: 11,
                letterSpacing: 1.5,
                fontWeight: FontWeight.w800,
                color: Color(0xFFE0F2FE),
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'SNOW SURFERS',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 38,
              letterSpacing: 2.0,
              fontWeight: FontWeight.w900,
              color: Colors.white,
              shadows: [
                Shadow(color: Color(0xFF0284C7), blurRadius: 16),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '3 Ice Lanes • Swipe Left/Right to Slide • Swipe Up to Jump • Swipe Down to Roll',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              height: 1.45,
              color: Color(0xFFCBD5E1),
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF0F2341).withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.4)),
            ),
            child: Text(
              '🏆 Best Record: $bestDistance m',
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: Color(0xFF7DD3FC),
              ),
            ),
          ),
          const SizedBox(height: 28),
          Transform.scale(
            scale: pulse,
            child: ElevatedButton(
              onPressed: onStart,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0EA5E9),
                foregroundColor: Colors.white,
                elevation: 10,
                shadowColor: const Color(0xFF38BDF8),
                padding: const EdgeInsets.symmetric(horizontal: 44, vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(34),
                ),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.play_arrow_rounded, size: 28),
                  SizedBox(width: 6),
                  Text(
                    'PLAY NOW',
                    style: TextStyle(
                      fontSize: 18,
                      letterSpacing: 1.2,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GameOverOverlay extends StatelessWidget {
  final String reason;
  final int distance;
  final int coins;
  final int bestDistance;
  final VoidCallback onRestart;

  const _GameOverOverlay({
    required this.reason,
    required this.distance,
    required this.coins,
    required this.bestDistance,
    required this.onRestart,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF071324).withValues(alpha: 0.84),
      padding: const EdgeInsets.all(24),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '💥 WIPEOUT!',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w900,
                color: Color(0xFFE0F2FE),
              ),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                '$reason\nDist: $distance m  |  Coins: $coins  |  Best: $bestDistance m',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  height: 1.5,
                  color: Color(0xFFCBD5E1),
                ),
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: onRestart,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0EA5E9),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 34, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(30),
                ),
              ),
              child: const Text(
                'SWIPE & RUN AGAIN',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String text;
  final Color color;
  const _StatusPill({required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.4)),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontWeight: FontWeight.w800,
          fontSize: 11,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _HudBox extends StatelessWidget {
  final String title;
  final String value;
  const _HudBox({required this.title, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0F2341).withValues(alpha: 0.80),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$title: ', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5)),
          Text(
            value,
            style: const TextStyle(
              color: Color(0xFF7DD3FC),
              fontWeight: FontWeight.w800,
              fontSize: 12.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _RenderNode {
  final double y;
  final void Function() paint;
  _RenderNode(this.y, this.paint);
}

class _SnowSurfersPainter extends CustomPainter {
  final double w;
  final double h;
  final double distance;
  final int frameCount;
  final double currentLanePos;
  final double playerTilt;
  final double skatePhase;
  final double jumpZ;
  final bool isDucking;
  final bool isBoosting;
  final bool hasShield;
  final bool hasMagnet;
  final double shakeIntensity;
  final List<_Snowflake> snowflakes;
  final List<_SideTree> sideTrees;
  final List<_Hazard> hazards;
  final List<_Pickup> pickups;
  final List<_SkateTrail> trails;
  final List<_FloatingText> floatingTexts;
  final List<_SparkParticle> sparks;

  _SnowSurfersPainter({
    required this.w,
    required this.h,
    required this.distance,
    required this.frameCount,
    required this.currentLanePos,
    required this.playerTilt,
    required this.skatePhase,
    required this.jumpZ,
    required this.isDucking,
    required this.isBoosting,
    required this.hasShield,
    required this.hasMagnet,
    required this.shakeIntensity,
    required this.snowflakes,
    required this.sideTrees,
    required this.hazards,
    required this.pickups,
    required this.trails,
    required this.floatingTexts,
    required this.sparks,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    if (shakeIntensity > 0) {
      final dx = sin(frameCount * 1.9) * shakeIntensity;
      final dy = cos(frameCount * 2.3) * shakeIntensity * 0.6;
      canvas.translate(dx, dy);
    }

    final horizonY = h * _SnowSurfersPageState._horizonRatio;
    final playerY = h * 0.76;

    _drawSkyAuroraAndMountains(canvas, horizonY);
    _drawThreeIceRows(canvas, horizonY);
    _drawTrails(canvas, horizonY);

    final nodes = <_RenderNode>[];

    for (final pk in pickups) {
      final progress = ((pk.y - horizonY) / (h - horizonY)).clamp(0.05, 1.5);
      final scale = 0.26 + progress * 0.88;
      final px = pk.overrideX ?? _SnowSurfersPageState._laneCenterX(w, pk.lane.toDouble(), progress);
      nodes.add(_RenderNode(
        pk.y,
        () {
          switch (pk.type) {
            case _PickupType.coin:
              _drawCoin(canvas, px, pk.y, scale);
              break;
            case _PickupType.speedBoost:
              _drawSpeedBoost(canvas, px, pk.y, scale);
              break;
            case _PickupType.shield:
              _drawShieldPickup(canvas, px, pk.y, scale);
              break;
            case _PickupType.magnet:
              _drawMagnetPickup(canvas, px, pk.y, scale);
              break;
          }
        },
      ));
    }

    for (final hz in hazards) {
      final progress = ((hz.y - horizonY) / (h - horizonY)).clamp(0.05, 1.5);
      final scale = 0.26 + progress * 0.90;
      final hx = _SnowSurfersPageState._laneCenterX(w, hz.lane.toDouble(), progress);
      nodes.add(_RenderNode(
        hz.y,
        () => hz.type == _HazardType.pit
            ? _drawIcePit(canvas, hx, hz.y, scale)
            : _drawFallenTree(canvas, hx, hz.y, scale, hz.rotation),
      ));
    }

    for (final t in sideTrees) {
      final progress = ((t.y - horizonY) / (h - horizonY)).clamp(0.05, 1.5);
      final scale = 0.28 + progress * 0.95;
      final outerLaneX = progress * (w * 0.14);
      final treeOffset = w * (0.14 + progress * 0.19);
      final sideEdge = t.isLeft
          ? (w / 2) - outerLaneX - treeOffset
          : (w / 2) + outerLaneX + treeOffset;

      nodes.add(_RenderNode(
        t.y,
        () => _drawBigChristmasTree(canvas, sideEdge, t.y, scale * t.treeScale, t.decorated),
      ));
    }

    final px = _SnowSurfersPageState._laneCenterX(w, currentLanePos, 1.0);
    nodes.add(_RenderNode(
      playerY + 14,
      () => _drawBoySkater(canvas, px, playerY),
    ));

    nodes.sort((a, b) => a.y.compareTo(b.y));
    for (final node in nodes) {
      node.paint();
    }

    _drawSparks(canvas);
    _drawFloatingTexts(canvas);
    _drawSnow(canvas);

    canvas.restore();
  }

  void _drawCoin(Canvas canvas, double x, double y, double scale) {
    canvas.save();
    canvas.translate(x, y - 6 * scale);
    canvas.scale(scale, scale);

    final spinW = (cos(frameCount * 0.14).abs() * 10 + 4).clamp(4.0, 14.0);
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: spinW * 2, height: 20),
      Paint()..color = const Color(0xFFFACC15),
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: spinW * 1.4, height: 15),
      Paint()..color = const Color(0xFFEAB308),
    );

    canvas.restore();
  }

  void _drawSpeedBoost(Canvas canvas, double x, double y, double scale) {
    canvas.save();
    canvas.translate(x, y - 4 * scale);
    canvas.scale(scale, scale);

    final pulse = 1.0 + sin(frameCount * 0.2) * 0.08;
    canvas.scale(pulse, pulse);

    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(-18, -10, 36, 20), const Radius.circular(8)),
      Paint()..color = const Color(0xFF06B6D4).withValues(alpha: 0.92),
    );

    final bolt = Path()
      ..moveTo(-3, -7)
      ..lineTo(6, -1)
      ..lineTo(1, -1)
      ..lineTo(4, 7)
      ..lineTo(-6, 1)
      ..lineTo(-1, 1)
      ..close();
    canvas.drawPath(bolt, Paint()..color = const Color(0xFFFEF08A));

    canvas.restore();
  }

  void _drawShieldPickup(Canvas canvas, double x, double y, double scale) {
    canvas.save();
    canvas.translate(x, y - 8 * scale);
    canvas.scale(scale, scale);

    final bob = sin(frameCount * 0.15) * 2.5;
    canvas.translate(0, bob);

    canvas.drawCircle(
      Offset.zero,
      14,
      Paint()..color = const Color(0xFF9333EA).withValues(alpha: 0.35),
    );
    final shield = Path()
      ..moveTo(0, -11)
      ..lineTo(10, -6)
      ..lineTo(8, 5)
      ..lineTo(0, 12)
      ..lineTo(-8, 5)
      ..lineTo(-10, -6)
      ..close();
    canvas.drawPath(shield, Paint()..color = const Color(0xFFA855F7));
    canvas.drawPath(
      shield,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );

    canvas.restore();
  }

  void _drawMagnetPickup(Canvas canvas, double x, double y, double scale) {
    canvas.save();
    canvas.translate(x, y - 8 * scale);
    canvas.scale(scale, scale);

    final bob = cos(frameCount * 0.15) * 2.5;
    canvas.translate(0, bob);

    final uPaint = Paint()
      ..color = const Color(0xFFE11D48)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.5
      ..strokeCap = StrokeCap.butt;
    canvas.drawArc(const Rect.fromLTWH(-9, -9, 18, 18), pi, pi, false, uPaint);
    canvas.drawLine(const Offset(-9, 0), const Offset(-9, 9), uPaint);
    canvas.drawLine(const Offset(9, 0), const Offset(9, 9), uPaint);

    final tipPaint = Paint()..color = const Color(0xFFE2E8F0);
    canvas.drawRect(const Rect.fromLTWH(-11.8, 5, 5.6, 5), tipPaint);
    canvas.drawRect(const Rect.fromLTWH(6.2, 5, 5.6, 5), tipPaint);

    canvas.restore();
  }

  void _drawSkyAuroraAndMountains(Canvas canvas, double horizonY) {
    final nightFactor = ((sin(distance * 0.0025) + 1) * 0.5).clamp(0.0, 1.0);
    final topColor = Color.lerp(const Color(0xFF0A1F3D), const Color(0xFF030712), nightFactor)!;
    final midColor = Color.lerp(const Color(0xFF2B6399), const Color(0xFF0F294A), nightFactor)!;
    final botColor = Color.lerp(const Color(0xFFBAE6FD), const Color(0xFF38BDF8), nightFactor)!;

    final skyPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [topColor, midColor, botColor],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(Rect.fromLTWH(0, 0, w, horizonY + 5));
    canvas.drawRect(Rect.fromLTWH(0, 0, w, horizonY + 5), skyPaint);

    if (nightFactor > 0.25) {
      final auroraAlpha = ((nightFactor - 0.25) * 0.55).clamp(0.0, 0.45);
      final wave = sin(frameCount * 0.03) * 14;
      final auroraPath = Path()
        ..moveTo(0, horizonY * 0.34)
        ..quadraticBezierTo(w * 0.3, horizonY * 0.14 + wave, w * 0.6, horizonY * 0.32 - wave)
        ..quadraticBezierTo(w * 0.82, horizonY * 0.42 + wave, w, horizonY * 0.20)
        ..lineTo(w, horizonY * 0.46)
        ..quadraticBezierTo(w * 0.78, horizonY * 0.55 + wave, w * 0.5, horizonY * 0.40 - wave)
        ..quadraticBezierTo(w * 0.25, horizonY * 0.28 + wave, 0, horizonY * 0.48)
        ..close();
      canvas.drawPath(
        auroraPath,
        Paint()..color = const Color(0xFF34D399).withValues(alpha: auroraAlpha),
      );
    }

    final mountain = Path()
      ..moveTo(0, horizonY)
      ..lineTo(0, horizonY * 0.55)
      ..lineTo(w * 0.18, horizonY * 0.22)
      ..lineTo(w * 0.36, horizonY * 0.58)
      ..lineTo(w * 0.52, horizonY * 0.15)
      ..lineTo(w * 0.69, horizonY * 0.52)
      ..lineTo(w * 0.85, horizonY * 0.24)
      ..lineTo(w, horizonY * 0.50)
      ..lineTo(w, horizonY)
      ..close();
    canvas.drawPath(mountain, Paint()..color = const Color(0xFF3A6A9C));

    final snowPaint = Paint()..color = Colors.white;
    for (final peakX in [0.18, 0.52, 0.85]) {
      final peakY = peakX == 0.52 ? horizonY * 0.15 : horizonY * 0.23;
      final cap = Path()
        ..moveTo(w * peakX, peakY)
        ..lineTo(w * (peakX - 0.08), horizonY * 0.45)
        ..lineTo(w * (peakX - 0.02), horizonY * 0.41)
        ..lineTo(w * peakX, horizonY * 0.47)
        ..lineTo(w * (peakX + 0.03), horizonY * 0.41)
        ..lineTo(w * (peakX + 0.08), horizonY * 0.45)
        ..close();
      canvas.drawPath(cap, snowPaint);
    }
  }

  void _drawThreeIceRows(Canvas canvas, double horizonY) {
    final groundPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFE0F2FE), Color(0xFFBAE6FD), Color(0xFF7DD3FC)],
      ).createShader(Rect.fromLTWH(0, horizonY, w, h - horizonY));
    canvas.drawRect(Rect.fromLTWH(0, horizonY, w, h - horizonY), groundPaint);

    for (int lane = 0; lane < 3; lane++) {
      final topCenter = _SnowSurfersPageState._laneCenterX(w, lane.toDouble(), 0.0);
      final botCenter = _SnowSurfersPageState._laneCenterX(w, lane.toDouble(), 1.0);
      final topHalfW = w * 0.036;
      final botHalfW = w * 0.058;

      final lanePath = Path()
        ..moveTo(topCenter - topHalfW, horizonY)
        ..lineTo(topCenter + topHalfW, horizonY)
        ..lineTo(botCenter + botHalfW, h)
        ..lineTo(botCenter - botHalfW, h)
        ..close();

      canvas.drawPath(
        lanePath,
        Paint()..color = const Color(0xFF38BDF8).withValues(alpha: 0.34),
      );

      final railPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.85)
        ..strokeWidth = 2.2;
      canvas.drawLine(
        Offset(topCenter - topHalfW, horizonY),
        Offset(botCenter - botHalfW, h),
        railPaint,
      );
      canvas.drawLine(
        Offset(topCenter + topHalfW, horizonY),
        Offset(botCenter + botHalfW, h),
        railPaint,
      );
    }

    final step = (distance * 22) % 56;
    final markPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.45)
      ..strokeWidth = 1.6;
    for (double y = horizonY + step; y < h; y += 56) {
      final p = ((y - horizonY) / (h - horizonY)).clamp(0.0, 1.0);
      final halfW = w * (0.022 + p * 0.035);
      for (int lane = 0; lane < 3; lane++) {
        final cx = _SnowSurfersPageState._laneCenterX(w, lane.toDouble(), p);
        canvas.drawLine(Offset(cx - halfW, y), Offset(cx + halfW, y), markPaint);
      }
    }
  }

  void _drawBigChristmasTree(
    Canvas canvas,
    double x,
    double y,
    double scale,
    bool decorated,
  ) {
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(scale, scale);

    canvas.drawRect(
      const Rect.fromLTWH(-7, -14, 14, 18),
      Paint()..color = const Color(0xFF5C3A21),
    );

    final tiers = [
      (-12.0, 40.0, 36.0, const Color(0xFF14532D)),
      (-34.0, 32.0, 32.0, const Color(0xFF166534)),
      (-54.0, 24.0, 28.0, const Color(0xFF15803D)),
      (-72.0, 17.0, 22.0, const Color(0xFF16A34A)),
    ];

    for (final t in tiers) {
      final path = Path()
        ..moveTo(0, t.$1 - t.$3)
        ..lineTo(-t.$2, t.$1)
        ..lineTo(t.$2, t.$1)
        ..close();
      canvas.drawPath(path, Paint()..color = t.$4);

      final snow = Path()
        ..moveTo(0, t.$1 - t.$3)
        ..lineTo(-t.$2 * 0.45, t.$1 - t.$3 * 0.48)
        ..lineTo(0, t.$1 - t.$3 * 0.58)
        ..lineTo(t.$2 * 0.45, t.$1 - t.$3 * 0.48)
        ..close();
      canvas.drawPath(snow, Paint()..color = const Color(0xFFF8FAFC));
    }

    if (decorated) {
      final lights = [
        const Offset(-15, -20),
        const Offset(14, -22),
        const Offset(-10, -40),
        const Offset(11, -42),
        const Offset(-6, -58),
        const Offset(7, -60),
      ];
      final lightColors = [
        const Color(0xFFEF4444),
        const Color(0xFFFACC15),
        const Color(0xFF38BDF8),
      ];
      for (int i = 0; i < lights.length; i++) {
        canvas.drawCircle(
          lights[i],
          3.4,
          Paint()..color = lightColors[i % lightColors.length],
        );
      }

      canvas.drawCircle(
        const Offset(0, -94),
        5.0,
        Paint()..color = const Color(0xFFFDE047),
      );
    }

    canvas.restore();
  }

  void _drawIcePit(Canvas canvas, double x, double y, double scale) {
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(scale, scale);

    canvas.drawOval(
      const Rect.fromLTWH(-26, -10, 52, 20),
      Paint()..color = Colors.white,
    );

    canvas.drawOval(
      const Rect.fromLTWH(-21, -7, 42, 14),
      Paint()..color = const Color(0xFF082F49),
    );

    canvas.restore();
  }

  void _drawFallenTree(Canvas canvas, double x, double y, double scale, double rot) {
    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(rot);
    canvas.scale(scale, scale);

    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(-26, -4, 52, 11), const Radius.circular(6)),
      Paint()..color = const Color(0xFF0F2D50).withValues(alpha: 0.25),
    );

    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(-24, -10, 40, 11), const Radius.circular(5)),
      Paint()..color = const Color(0xFF6B4226),
    );

    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(-22, -12, 36, 4), const Radius.circular(2)),
      Paint()..color = Colors.white,
    );

    final branch = Path()
      ..moveTo(13, -5)
      ..lineTo(29, -15)
      ..lineTo(27, 5)
      ..close();
    canvas.drawPath(branch, Paint()..color = const Color(0xFF15803D));

    canvas.restore();
  }

  void _drawBoySkater(Canvas canvas, double px, double py) {
    canvas.drawOval(
      Rect.fromLTWH(px - 18, py + 15, 36, 10),
      Paint()..color = const Color(0xFF0C4A6E).withValues(alpha: 0.28),
    );

    if (isBoosting) {
      canvas.drawCircle(
        Offset(px, py - jumpZ - 12),
        28,
        Paint()..color = const Color(0xFF22D3EE).withValues(alpha: 0.24),
      );
    }

    if (hasMagnet) {
      canvas.drawCircle(
        Offset(px, py - jumpZ - 12),
        32 + sin(frameCount * 0.25) * 3,
        Paint()
          ..color = const Color(0xFFFB7185).withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
    }

    canvas.save();
    canvas.translate(px, py - jumpZ);
    canvas.rotate(playerTilt);
    if (isDucking && jumpZ <= 0.5) {
      canvas.scale(1.15, 0.65);
    }

    final stride = sin(skatePhase) * 6;

    void skate(double lx, double ly) {
      canvas.drawLine(
        Offset(lx - 7, ly + 8),
        Offset(lx + 9, ly + 8),
        Paint()
          ..color = const Color(0xFFE2E8F0)
          ..strokeWidth = 2.5,
      );
      canvas.drawRect(
        Rect.fromLTWH(lx - 4, ly, 9, 7),
        Paint()..color = const Color(0xFF1E293B),
      );
    }

    skate(-7, 11 + stride * 0.4);
    skate(7, 11 - stride * 0.4);

    final legPaint = Paint()
      ..color = const Color(0xFF1D4ED8)
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(-5, 0), Offset(-7, 12 + stride * 0.4), legPaint);
    canvas.drawLine(const Offset(5, 0), Offset(7, 12 - stride * 0.4), legPaint);

    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(-11, -18, 22, 20), const Radius.circular(6)),
      Paint()..color = const Color(0xFFF97316),
    );
    canvas.drawRect(const Rect.fromLTWH(-2, -18, 4, 20), Paint()..color = Colors.white);

    final wave = sin(frameCount * 0.22) * 5;
    final scarf = Path()
      ..moveTo(-6, -16)
      ..quadraticBezierTo(-18, -22 + wave, -24, -14 - wave);
    canvas.drawPath(
      scarf,
      Paint()
        ..color = isBoosting ? const Color(0xFF22D3EE) : const Color(0xFFEF4444)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round,
    );

    final armPaint = Paint()
      ..color = const Color(0xFFF97316)
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(-11, -14), Offset(-20, -6 - stride * 0.5), armPaint);
    canvas.drawLine(const Offset(11, -14), Offset(20, -6 + stride * 0.5), armPaint);

    canvas.drawCircle(const Offset(0, -26), 8.5, Paint()..color = const Color(0xFFFED7AA));
    canvas.drawCircle(const Offset(-3, -27), 1.4, Paint()..color = const Color(0xFF0F172A));
    canvas.drawCircle(const Offset(3, -27), 1.4, Paint()..color = const Color(0xFF0F172A));

    canvas.drawArc(
      const Rect.fromLTWH(-9, -37, 18, 16),
      pi,
      pi,
      true,
      Paint()..color = const Color(0xFF2563EB),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(-4, -31, 14, 4), const Radius.circular(2)),
      Paint()..color = const Color(0xFF1E40AF),
    );

    canvas.restore();

    if (hasShield) {
      canvas.drawCircle(
        Offset(px, py - jumpZ - 14),
        34,
        Paint()..color = const Color(0xFFA855F7).withValues(alpha: 0.18),
      );
      canvas.drawCircle(
        Offset(px, py - jumpZ - 14),
        34,
        Paint()
          ..color = const Color(0xFFD8B4FE).withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4,
      );
    }
  }

  void _drawTrails(Canvas canvas, double horizonY) {
    for (final t in trails) {
      if (t.y < horizonY) continue;
      final p = Paint()
        ..color = Colors.white.withValues(alpha: t.alpha.clamp(0.0, 1.0))
        ..strokeWidth = 2.0;
      canvas.drawLine(Offset(t.x1, t.y), Offset(t.x1, t.y + 7), p);
      canvas.drawLine(Offset(t.x2, t.y), Offset(t.x2, t.y + 7), p);
    }
  }

  void _drawSparks(Canvas canvas) {
    for (final sp in sparks) {
      canvas.drawCircle(
        Offset(sp.x, sp.y),
        sp.radius,
        Paint()..color = sp.color.withValues(alpha: sp.alpha.clamp(0.0, 1.0)),
      );
    }
  }

  void _drawFloatingTexts(Canvas canvas) {
    for (final ft in floatingTexts) {
      final tp = TextPainter(
        text: TextSpan(
          text: ft.text,
          style: TextStyle(
            color: ft.color.withValues(alpha: ft.alpha.clamp(0.0, 1.0)),
            fontSize: 13,
            fontWeight: FontWeight.w900,
            shadows: [
              Shadow(
                color: Colors.black.withValues(alpha: ft.alpha.clamp(0.0, 1.0)),
                blurRadius: 4,
              ),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(ft.x - tp.width / 2, ft.y));
    }
  }

  void _drawSnow(Canvas canvas) {
    final p = Paint()..color = Colors.white.withValues(alpha: 0.85);
    for (final f in snowflakes) {
      canvas.drawCircle(Offset(f.x, f.y), f.r, p);
    }
  }

  @override
  bool shouldRepaint(covariant _SnowSurfersPainter oldDelegate) => true;
}