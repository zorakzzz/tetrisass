import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const TetrisApp());

// ─────────────────────────────────────────────────────────────
//  CONFIGURAÇÕES: dificuldades, cores e formatos das peças
// ─────────────────────────────────────────────────────────────

enum Difficulty {
  //        nome      descrição                          nível  ms   fator  linhas minMs lixo
  facil('Fácil', 'Lento e tranquilo', 1, 900, 0.90, 10, 150, 0),
  medio('Médio', 'Começa mais rápido', 3, 650, 0.88, 10, 100, 0),
  dificil('Difícil', 'Rápido + 4 linhas de lixo', 6, 450, 0.85, 10, 70, 4),
  insano('Insano', 'Velocidade extrema + 8 linhas de lixo', 10, 250, 0.84, 8, 40, 8);

  final String label;
  final String description;
  final int startLevel;
  final int baseMs; // intervalo de queda no nível inicial
  final double factor; // multiplicador do intervalo a cada nível
  final int linesPerLevel;
  final int minMs; // velocidade máxima
  final int garbageRows; // linhas aleatórias no início

  const Difficulty(this.label, this.description, this.startLevel, this.baseMs,
      this.factor, this.linesPerLevel, this.minMs, this.garbageRows);
}

// Índices: 0=I 1=O 2=T 3=S 4=Z 5=J 6=L  (no tabuleiro guardamos tipo+1; 8 = lixo)
const List<Color> kColors = [
  Colors.transparent,
  Color(0xFF00E5FF), // I - ciano
  Color(0xFFFFD600), // O - amarelo
  Color(0xFFAA00FF), // T - roxo
  Color(0xFF00E676), // S - verde
  Color(0xFFFF1744), // Z - vermelho
  Color(0xFF2979FF), // J - azul
  Color(0xFFFF9100), // L - laranja
  Color(0xFF78909C), // lixo - cinza
];

const List<List<List<int>>> kShapes = [
  // I
  [
    [0, 0, 0, 0],
    [1, 1, 1, 1],
    [0, 0, 0, 0],
    [0, 0, 0, 0],
  ],
  // O
  [
    [1, 1],
    [1, 1],
  ],
  // T
  [
    [0, 1, 0],
    [1, 1, 1],
    [0, 0, 0],
  ],
  // S
  [
    [0, 1, 1],
    [1, 1, 0],
    [0, 0, 0],
  ],
  // Z
  [
    [1, 1, 0],
    [0, 1, 1],
    [0, 0, 0],
  ],
  // J
  [
    [1, 0, 0],
    [1, 1, 1],
    [0, 0, 0],
  ],
  // L
  [
    [0, 0, 1],
    [1, 1, 1],
    [0, 0, 0],
  ],
];

// ─────────────────────────────────────────────────────────────
//  LÓGICA DO JOGO
// ─────────────────────────────────────────────────────────────

class Piece {
  final int type;
  final List<List<int>> m;
  final int x, y;

  const Piece(this.type, this.m, this.x, this.y);

  Piece copy({List<List<int>>? m, int? x, int? y}) =>
      Piece(type, m ?? this.m, x ?? this.x, y ?? this.y);

  Iterable<Point<int>> get cells sync* {
    for (var r = 0; r < m.length; r++) {
      for (var c = 0; c < m.length; c++) {
        if (m[r][c] != 0) yield Point(x + c, y + r);
      }
    }
  }

  Piece rotated(bool clockwise) {
    final n = m.length;
    final out = List.generate(n, (_) => List.filled(n, 0));
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        out[r][c] = clockwise ? m[n - 1 - c][r] : m[c][n - 1 - r];
      }
    }
    return copy(m: out);
  }
}

enum GameState { playing, paused, over }

class TetrisGame extends ChangeNotifier {
  static const int cols = 10;
  static const int rows = 20;
  static int highScore = 0;

  final Difficulty difficulty;
  final bool ghostEnabled;
  final Random _rng = Random();

  late List<List<int>> board;
  Piece? current;
  int? hold;
  bool canHold = true;
  final List<int> _queue = [];

  int score = 0;
  int lines = 0;
  int combo = -1;
  bool backToBack = false;
  String message = '';
  GameState state = GameState.playing;
  Timer? _timer;

  TetrisGame(this.difficulty, this.ghostEnabled) {
    reset();
  }

  int get level => difficulty.startLevel + lines ~/ difficulty.linesPerLevel;

  Duration get gravity {
    final ms = difficulty.baseMs * pow(difficulty.factor, level - difficulty.startLevel);
    return Duration(milliseconds: max(difficulty.minMs, ms.round()));
  }

  List<int> get nextPieces {
    _fillQueue();
    return _queue.take(3).toList();
  }

  void reset() {
    board = List.generate(rows, (_) => List.filled(cols, 0));
    _addGarbage(difficulty.garbageRows);
    score = 0;
    lines = 0;
    combo = -1;
    backToBack = false;
    message = '';
    hold = null;
    canHold = true;
    _queue.clear();
    state = GameState.playing;
    _spawn();
    _restartTimer();
    notifyListeners();
  }

  void _addGarbage(int n) {
    for (var i = 0; i < n; i++) {
      final row = rows - 1 - i;
      final hole = _rng.nextInt(cols);
      for (var c = 0; c < cols; c++) {
        board[row][c] = (c != hole && _rng.nextDouble() < 0.8) ? 8 : 0;
      }
    }
  }

  // Sacola de 7 peças: todas aparecem uma vez antes de repetir
  void _fillQueue() {
    while (_queue.length < 7) {
      final bag = [0, 1, 2, 3, 4, 5, 6]..shuffle(_rng);
      _queue.addAll(bag);
    }
  }

  Piece _newPiece(int type) {
    final m = kShapes[type];
    final n = m.length;
    return Piece(type, m, (cols - n) ~/ 2, type == 0 ? -1 : 0);
  }

  void _spawn({int? type}) {
    if (type == null) {
      _fillQueue();
      type = _queue.removeAt(0);
    }
    final p = _newPiece(type);
    if (_collides(p)) {
      current = p;
      _gameOver();
    } else {
      current = p;
    }
  }

  bool _collides(Piece p) {
    for (final c in p.cells) {
      if (c.x < 0 || c.x >= cols || c.y >= rows) return true;
      if (c.y >= 0 && board[c.y][c.x] != 0) return true;
    }
    return false;
  }

  void _restartTimer() {
    _timer?.cancel();
    if (state == GameState.playing) {
      _timer = Timer.periodic(gravity, (_) => _tick());
    }
  }

  void _tick() {
    if (state != GameState.playing || current == null) return;
    final np = current!.copy(y: current!.y + 1);
    if (!_collides(np)) {
      current = np;
    } else {
      _lock();
    }
    notifyListeners();
  }

  // ── Ações do jogador ──

  void move(int dx) {
    if (state != GameState.playing || current == null) return;
    final np = current!.copy(x: current!.x + dx);
    if (!_collides(np)) {
      current = np;
      notifyListeners();
    }
  }

  void softDrop() {
    if (state != GameState.playing || current == null) return;
    final np = current!.copy(y: current!.y + 1);
    if (!_collides(np)) {
      current = np;
      score += 1;
      _updateHigh();
      notifyListeners();
    }
  }

  void hardDrop() {
    if (state != GameState.playing || current == null) return;
    var p = current!;
    var dist = 0;
    while (!_collides(p.copy(y: p.y + 1))) {
      p = p.copy(y: p.y + 1);
      dist++;
    }
    current = p;
    score += 2 * dist;
    _lock();
    _restartTimer();
    notifyListeners();
  }

  void rotate(bool clockwise) {
    if (state != GameState.playing || current == null) return;
    if (current!.type == 1) return; // O não gira
    final r = current!.rotated(clockwise);
    // "wall kicks" simples: tenta deslocar para os lados / para cima
    const kicks = [
      [0, 0], [-1, 0], [1, 0], [-2, 0], [2, 0], [0, -1], [-1, -1], [1, -1]
    ];
    for (final k in kicks) {
      final t = r.copy(x: r.x + k[0], y: r.y + k[1]);
      if (!_collides(t)) {
        current = t;
        notifyListeners();
        return;
      }
    }
  }

  void holdPiece() {
    if (state != GameState.playing || current == null || !canHold) return;
    final t = current!.type;
    if (hold == null) {
      hold = t;
      _spawn();
    } else {
      final swap = hold!;
      hold = t;
      _spawn(type: swap);
    }
    canHold = false;
    notifyListeners();
  }

  void togglePause() {
    if (state == GameState.playing) {
      state = GameState.paused;
      _timer?.cancel();
    } else if (state == GameState.paused) {
      state = GameState.playing;
      _restartTimer();
    }
    notifyListeners();
  }

  // Posição da peça fantasma
  Piece? get ghost {
    if (current == null) return null;
    var p = current!;
    while (!_collides(p.copy(y: p.y + 1))) {
      p = p.copy(y: p.y + 1);
    }
    return p;
  }

  // ── Travar peça, limpar linhas, pontuar ──

  void _lock() {
    final p = current!;
    for (final c in p.cells) {
      if (c.y < 0) {
        _gameOver();
        return;
      }
      board[c.y][c.x] = p.type + 1;
    }
    _clearLines();
    canHold = true;
    _spawn();
  }

  void _clearLines() {
    final remaining = board.where((row) => row.contains(0)).toList();
    final cleared = rows - remaining.length;

    if (cleared == 0) {
      combo = -1;
      message = '';
      return;
    }

    while (remaining.length < rows) {
      remaining.insert(0, List.filled(cols, 0));
    }
    board = remaining;

    const base = [0, 100, 300, 500, 800];
    var pts = base[cleared] * level;
    var text = const ['', 'Simples', 'Duplo', 'Triplo', 'TETRIS!'][cleared];

    if (cleared == 4) {
      if (backToBack) {
        pts = (pts * 1.5).round();
        text = 'Back-to-back TETRIS!';
      }
      backToBack = true;
    } else {
      backToBack = false;
    }

    combo++;
    if (combo > 0) {
      pts += 50 * combo * level;
      text += ' • Combo x$combo';
    }

    if (board.every((row) => row.every((c) => c == 0))) {
      pts += 1000 * level;
      text += ' • Perfect Clear!';
    }

    score += pts;
    lines += cleared;
    message = text;
    _updateHigh();
    _restartTimer(); // o nível pode ter mudado
  }

  void _updateHigh() {
    if (score > highScore) highScore = score;
  }

  void _gameOver() {
    state = GameState.over;
    _timer?.cancel();
    _updateHigh();
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

// ─────────────────────────────────────────────────────────────
//  DESENHO
// ─────────────────────────────────────────────────────────────

void drawCell(Canvas canvas, Rect r, Color c, {int alpha = 255}) {
  final rect = r.deflate(0.6);
  final rr = RRect.fromRectAndRadius(rect, Radius.circular(rect.width * 0.14));
  canvas.drawRRect(rr, Paint()..color = c.withAlpha(alpha));
  canvas.drawRect(
    Rect.fromLTWH(rect.left + rect.width * 0.12, rect.top + rect.height * 0.10,
        rect.width * 0.76, rect.height * 0.16),
    Paint()..color = Colors.white.withAlpha((alpha * 0.35).toInt()),
  );
  canvas.drawRect(
    Rect.fromLTWH(rect.left + rect.width * 0.12, rect.bottom - rect.height * 0.26,
        rect.width * 0.76, rect.height * 0.16),
    Paint()..color = Colors.black.withAlpha((alpha * 0.25).toInt()),
  );
}

class BoardPainter extends CustomPainter {
  final TetrisGame game;
  BoardPainter(this.game) : super(repaint: game);

  @override
  void paint(Canvas canvas, Size size) {
    final cw = size.width / TetrisGame.cols;
    final ch = size.height / TetrisGame.rows;

    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF111627));

    final grid = Paint()
      ..color = Colors.white.withAlpha(14)
      ..strokeWidth = 1;
    for (var c = 1; c < TetrisGame.cols; c++) {
      canvas.drawLine(Offset(c * cw, 0), Offset(c * cw, size.height), grid);
    }
    for (var r = 1; r < TetrisGame.rows; r++) {
      canvas.drawLine(Offset(0, r * ch), Offset(size.width, r * ch), grid);
    }

    // peças travadas
    for (var r = 0; r < TetrisGame.rows; r++) {
      for (var c = 0; c < TetrisGame.cols; c++) {
        final v = game.board[r][c];
        if (v != 0) {
          drawCell(canvas, Rect.fromLTWH(c * cw, r * ch, cw, ch), kColors[v]);
        }
      }
    }

    // peça fantasma
    if (game.ghostEnabled && game.state != GameState.over) {
      final g = game.ghost;
      if (g != null) {
        for (final p in g.cells) {
          if (p.y < 0) continue;
          final rect = Rect.fromLTWH(p.x * cw, p.y * ch, cw, ch).deflate(1.5);
          canvas.drawRRect(
            RRect.fromRectAndRadius(rect, Radius.circular(cw * 0.12)),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..color = kColors[g.type + 1].withAlpha(140),
          );
        }
      }
    }

    // peça atual
    final cur = game.current;
    if (cur != null) {
      for (final p in cur.cells) {
        if (p.y < 0) continue;
        drawCell(canvas, Rect.fromLTWH(p.x * cw, p.y * ch, cw, ch), kColors[cur.type + 1]);
      }
    }

    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white24,
    );
  }

  @override
  bool shouldRepaint(covariant BoardPainter old) => true;
}

class MiniPiecePainter extends CustomPainter {
  final int? type;
  final bool dimmed;
  MiniPiecePainter(this.type, {this.dimmed = false});

  @override
  void paint(Canvas canvas, Size size) {
    if (type == null) return;
    final m = kShapes[type!];
    var minR = 99, maxR = -1, minC = 99, maxC = -1;
    for (var r = 0; r < m.length; r++) {
      for (var c = 0; c < m.length; c++) {
        if (m[r][c] != 0) {
          minR = min(minR, r);
          maxR = max(maxR, r);
          minC = min(minC, c);
          maxC = max(maxC, c);
        }
      }
    }
    final bw = maxC - minC + 1;
    final bh = maxR - minR + 1;
    final cell = min(size.width / 4, size.height / 3);
    final ox = (size.width - bw * cell) / 2;
    final oy = (size.height - bh * cell) / 2;
    for (var r = minR; r <= maxR; r++) {
      for (var c = minC; c <= maxC; c++) {
        if (m[r][c] != 0) {
          drawCell(
            canvas,
            Rect.fromLTWH(ox + (c - minC) * cell, oy + (r - minR) * cell, cell, cell),
            kColors[type! + 1],
            alpha: dimmed ? 90 : 255,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant MiniPiecePainter old) =>
      old.type != type || old.dimmed != dimmed;
}

// ─────────────────────────────────────────────────────────────
//  TELAS
// ─────────────────────────────────────────────────────────────

class TetrisApp extends StatelessWidget {
  const TetrisApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tetris',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF0B0E1A),
      ),
      home: const MenuScreen(),
    );
  }
}

class MenuScreen extends StatefulWidget {
  const MenuScreen({super.key});

  @override
  State<MenuScreen> createState() => _MenuScreenState();
}

class _MenuScreenState extends State<MenuScreen> {
  Difficulty selected = Difficulty.facil;
  bool ghost = true;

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
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _title(),
                  const SizedBox(height: 28),
                  const Text('Dificuldade',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  for (final d in Difficulty.values)
                    Card(
                      color: selected == d ? const Color(0xFF1E2A55) : const Color(0xFF151A2E),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: selected == d ? Colors.cyanAccent : Colors.transparent,
                          width: 1.5,
                        ),
                      ),
                      child: ListTile(
                        title: Text(d.label),
                        subtitle: Text('${d.description} • nível inicial ${d.startLevel}'),
                        trailing: selected == d
                            ? const Icon(Icons.check_circle, color: Colors.cyanAccent)
                            : null,
                        onTap: () => setState(() => selected = d),
                      ),
                    ),
                  SwitchListTile(
                    title: const Text('Peça fantasma'),
                    subtitle: const Text('Mostra onde a peça vai cair'),
                    value: ghost,
                    onChanged: (v) => setState(() => ghost = v),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(padding: const EdgeInsets.all(16)),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('JOGAR', style: TextStyle(fontSize: 18)),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => GameScreen(difficulty: selected, ghost: ghost)),
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Teclado: ← → mover • ↓ descer • ↑/X girar • Z girar ao contrário\n'
                    'Espaço: queda instantânea • C/Shift: guardar peça • P/Esc: pausar',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white54, fontSize: 12, height: 1.5),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _title() {
    const letters = 'TETRIS';
    const colors = [3, 7, 2, 4, 1, 5];
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < letters.length; i++)
          Text(
            letters[i],
            style: TextStyle(
              fontSize: 48,
              fontWeight: FontWeight.w900,
              color: kColors[colors[i]],
            ),
          ),
      ],
    );
  }
}

class GameScreen extends StatefulWidget {
  final Difficulty difficulty;
  final bool ghost;
  const GameScreen({super.key, required this.difficulty, required this.ghost});

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> {
  late final TetrisGame game;
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    game = TetrisGame(widget.difficulty, widget.ghost);
  }

  @override
  void dispose() {
    game.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final down = e is KeyDownEvent; // ações que não devem repetir

    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.keyA) {
      game.move(-1);
    } else if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.keyD) {
      game.move(1);
    } else if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.keyS) {
      game.softDrop();
    } else if (down &&
        (k == LogicalKeyboardKey.arrowUp ||
            k == LogicalKeyboardKey.keyX ||
            k == LogicalKeyboardKey.keyW)) {
      game.rotate(true);
    } else if (down && k == LogicalKeyboardKey.keyZ) {
      game.rotate(false);
    } else if (down && k == LogicalKeyboardKey.space) {
      game.hardDrop();
    } else if (down &&
        (k == LogicalKeyboardKey.keyC ||
            k == LogicalKeyboardKey.shiftLeft ||
            k == LogicalKeyboardKey.shiftRight)) {
      game.holdPiece();
    } else if (down && (k == LogicalKeyboardKey.keyP || k == LogicalKeyboardKey.escape)) {
      game.togglePause();
    } else if (down && k == LogicalKeyboardKey.enter && game.state == GameState.over) {
      game.reset();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: AnimatedBuilder(
            animation: game,
            builder: (context, _) => Column(
              children: [
                _topBar(),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
                    child: Center(
                      child: AspectRatio(aspectRatio: 0.5, child: _board()),
                    ),
                  ),
                ),
                _controls(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _board() {
    return Stack(
      fit: StackFit.expand,
      children: [
        CustomPaint(painter: BoardPainter(game)),
        if (game.state != GameState.playing) _overlay(),
      ],
    );
  }

  Widget _overlay() {
    final over = game.state == GameState.over;
    return Container(
      color: Colors.black.withAlpha(180),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(over ? 'FIM DE JOGO' : 'PAUSADO',
                style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900)),
            if (over) ...[
              const SizedBox(height: 8),
              Text('Pontos: ${game.score}'),
              Text('Recorde: ${TetrisGame.highScore}'),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: over ? game.reset : game.togglePause,
              child: Text(over ? 'Jogar de novo' : 'Continuar'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Menu'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    final next = game.nextPieces;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _pieceBox('GUARDADA', game.hold, 64, dimmed: !game.canHold),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${widget.difficulty.label} • Nível ${game.level}',
                    style: const TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold)),
                Text('Pontos: ${game.score}', style: const TextStyle(fontSize: 18)),
                Text('Recorde: ${TetrisGame.highScore}   Linhas: ${game.lines}',
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                SizedBox(
                  height: 16,
                  child: Text(game.message,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.amberAccent, fontSize: 12)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            children: [
              const Text('PRÓXIMAS', style: TextStyle(fontSize: 10, color: Colors.white54)),
              const SizedBox(height: 2),
              Row(
                children: [
                  for (var i = 0; i < next.length; i++)
                    _pieceBox(null, next[i], i == 0 ? 56 : 40),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pieceBox(String? label, int? type, double w, {bool dimmed = false}) {
    return Column(
      children: [
        if (label != null)
          Text(label, style: const TextStyle(fontSize: 10, color: Colors.white54)),
        if (label != null) const SizedBox(height: 2),
        Container(
          width: w,
          height: w * 0.75,
          margin: const EdgeInsets.only(right: 4),
          decoration: BoxDecoration(
            color: const Color(0xFF111627),
            border: Border.all(color: Colors.white24),
            borderRadius: BorderRadius.circular(6),
          ),
          child: CustomPaint(painter: MiniPiecePainter(type, dimmed: dimmed)),
        ),
      ],
    );
  }

  Widget _controls() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          RepeatButton(icon: Icons.chevron_left, repeat: true, onPress: () => game.move(-1)),
          RepeatButton(icon: Icons.keyboard_arrow_down, repeat: true, onPress: game.softDrop),
          RepeatButton(icon: Icons.chevron_right, repeat: true, onPress: () => game.move(1)),
          RepeatButton(icon: Icons.rotate_right, onPress: () => game.rotate(true)),
          RepeatButton(icon: Icons.vertical_align_bottom, onPress: game.hardDrop),
          RepeatButton(icon: Icons.swap_vert, onPress: game.holdPiece),
          RepeatButton(icon: Icons.pause, onPress: game.togglePause),
        ],
      ),
    );
  }
}

/// Botão que repete a ação enquanto está pressionado (para mover/descer)
class RepeatButton extends StatefulWidget {
  final IconData icon;
  final bool repeat;
  final VoidCallback onPress;

  const RepeatButton({
    super.key,
    required this.icon,
    required this.onPress,
    this.repeat = false,
  });

  @override
  State<RepeatButton> createState() => _RepeatButtonState();
}

class _RepeatButtonState extends State<RepeatButton> {
  Timer? _timer;

  void _start() {
    widget.onPress();
    if (!widget.repeat) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 180), () {
      _timer = Timer.periodic(const Duration(milliseconds: 55), (_) => widget.onPress());
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) => _start(),
      onTapUp: (_) => _stop(),
      onTapCancel: _stop,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: const Color(0xFF1E2A55),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(widget.icon, size: 26),
      ),
    );
  }
}
