import '../services/openplayer_native_resolver.dart';
import '../services/openplayer_service.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:chewie/chewie.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/channel.dart';
import '../services/anime1v_service.dart';
import '../services/xuper_moviezone_service.dart';
import '../services/storage_service.dart';
import '../services/ad_service.dart';
import '../services/archive_service.dart';
import '../services/stalker_service.dart';
import '../services/video_format_hint.dart';
import '../services/device_type.dart';
import '../services/cast_service.dart';
import '../services/content_store.dart';
import '../services/embed_resolver.dart';
import '../services/temporary_playback_links.dart';
import '../services/extraction_engine.dart';
import '../services/hls_variants.dart';
import '../services/playback_progress.dart';
import '../services/playback_source_fallback.dart';
import '../services/playback_startup_watchdog.dart';
import '../services/playback_engine_fallback_policy.dart';
import '../services/playback_engine_platform_router.dart';
import '../services/intro_skip_service.dart';
import '../services/remote_playback.dart';
import '../services/sync/profile_sync_engine.dart';
import '../services/subtitles/hourtv_subtitle_track.dart';
import '../services/subtitles/subtitle_controller.dart';
import '../services/subtitles/subtitle_discovery_service.dart';
import '../services/subtitles/subtitle_style.dart';
import '../services/subtitles/github_subtitle_repository.dart';
import '../services/subtitles/opensubtitles_repository.dart';
import '../services/subtitles/subtitle_identity.dart';
import 'hourtv_web_player.dart';
import 'hourtv_focusable.dart';
import 'hourtv_cast_controls_screen.dart';
import 'hourtv_cast_sheet.dart';
import 'hourtv_playback_center.dart';
import 'hourtv_server_selector.dart';
import 'hourtv_server_handoff.dart';
import 'hourtv_mobile_player_chrome.dart';
import 'hourtv_player_surfaces.dart';

const _hourRed = Color(0xFF00C781);
const _hourSurface = Color(0xFF101412);
const _hourMuted = Color(0xFFA6A6B0);
const _hourError = Color(0xFFFF5A66);

enum _VideoFitMode { automatic, contain, cover }

List<DeviceOrientation> hourTvPlayerOrientations({
  required bool forceLandscape,
}) => forceLandscape
    ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
    : const [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown];

String _formatPlaybackTime(Duration time) {
  String two(int number) => number.toString().padLeft(2, '0');
  final hours = time.inHours;
  final base =
      '${two(time.inMinutes.remainder(60))}:${two(time.inSeconds.remainder(60))}';
  return hours > 0 ? '${two(hours)}:$base' : base;
}

class PlayerScreen extends StatefulWidget {
  final Channel channel;
  final List<Channel> allChannels;
  final int? initialIndex;
  final String? initialUrl;

  /// Fuerza horizontal aunque el ajuste global "forceLandscape" este apagado.
  /// Lo usa el boton Expandir de TV en vivo: expandir en vertical no es
  /// pantalla completa util, el video queda como una franja en medio.
  final bool forceLandscape;

  /// Entrada desde la fila "Continuar viendo": reanuda la posicion guardada
  /// directamente, sin mostrar el dialogo de decision.
  final bool resumePlayback;

  /// Optional playback-scoped provider resolver. The normal route uses the
  /// shared extraction registry; callers can supply another registered source.
  final Future<EmbedResolution> Function(String, ExtractionRequest)?
  resolveEmbed;
  final Future<Channel> Function(Channel)? hydrateAnimeEpisode;
  final Future<ResolvedStream?> Function(String)? resolveAnimeEmbed;
  const PlayerScreen({
    super.key,
    required this.channel,
    required this.allChannels,
    this.initialIndex,
    this.initialUrl,
    this.forceLandscape = false,
    this.resumePlayback = false,
    this.resolveEmbed,
    this.hydrateAnimeEpisode,
    this.resolveAnimeEmbed,
  });
  @override
  // En el navegador el reproductor es el iframe del servidor (ver
  // HourTvWebPlayerState); en Android, el reproductor completo de siempre.
  // La plataforma no cambia mientras vive la pantalla.
  State<PlayerScreen> createState() =>
      // ignore: no_logic_in_create_state
      kIsWeb ? HourTvWebPlayerState() : _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  VideoPlayerController? _vc;
  ChewieController? _cc;
  double _videoAr = 0;
  bool _loading = true;
  bool _handoffStarted = false;
  int _playbackGeneration = 0;
  final _handoffReady = ValueNotifier(false);
  Duration _handoffStartPosition = Duration.zero;
  bool get _useServerHandoff =>
      !_isLive &&
      !DeviceProfile.isTv(context) &&
      !DeviceProfile.isDesktop(context);
  String? _err;
  bool _showList = false;
  int _idx = 0;
  final _screenFocus = FocusNode();
  bool _forcedLandscape = false;
  bool _forcedPortrait = false;
  bool _landscape = false;
  // Posición mientras se arrastra la barra: se busca al soltar, no en cada
  // píxel (cada seekTo reinicia el buffer del stream).
  final _scrubMs = ValueNotifier<double?>(null);
  static const _platform = MethodChannel('hourtv/device');
  Timer? _chromeTimer;
  Timer? _gestureTimer;
  Timer? _recoveryTimer;
  final PlaybackStartupWatchdog _startupProgressWatchdog =
      PlaybackStartupWatchdog();
  int _recoveryAttempt = 0;
  bool _chromeVisible = true;
  double _volume = 1;
  double _screenDim = 0;
  _VideoFitMode _videoFitMode = _VideoFitMode.automatic;
  bool _verticalGestureOnRight = true;
  String? _gestureLabel;
  String? _activeServerUrl;
  // URL del servidor del catálogo; puede diferir del CDN temporal al resolver
  // una fuente interna como MovieZone.
  String? _selectedServerUrl;
  String? _resolvedPlaybackUrl;
  Future<void> Function()? _releaseResolvedStream;
  // Cabeceras (Referer/User-Agent) que exige el video actual; tambien se
  // usan al transmitirlo al TV.
  Map<String, String> _playHeaders = const {};
  // Calidades del HLS maestro de la fuente actual; al elegir una se reproduce
  // esa variante (null = automática, el maestro).
  String? _hlsMasterUrl;
  List<HlsVariant> _hlsVariants = const [];
  int? _qualityHeight;
  // Orden de mirrors a probar para el canal actual; se reconstruye en cada
  // llamada "fresca" a _init (cambio de canal, seleccion manual de servidor,
  // botón Reintentar) y se recorre sola cuando un mirror falla en caliente.
  PlaybackSourcePlan? _sourcePlan;
  PlaybackEngineBackend _activePlaybackEngine = PlaybackEngineBackend.media3;
  Duration _lastStablePosition = Duration.zero;
  Duration _lastStableDuration = Duration.zero;
  double _lastStableSpeed = 1;
  bool _recoveringFromPlaybackError = false;
  // Estilo de subtitulos elegido en Perfil > Idioma y subtitulos. Chewie solo
  // pinta subtitulos dentro de sus controles (y aqui van desactivados), asi
  // que HourTV dibuja la linea de subtitulo con este estilo.
  SubtitleStyle _subtitleStyle = const SubtitleStyle();
  final SubtitleController _subtitleController = SubtitleController();
  final SubtitleDiscoveryService _subtitleDiscovery =
      SubtitleDiscoveryService();
  List<HourTvSubtitleTrack> _availableSubtitles = const [];
  HourTvSubtitleTrack _selectedSubtitle = HourTvSubtitleTrack.off;
  int _subtitleDiscoveryGeneration = 0;
  // Solo se guarda si hay transmision activa, para pintar el boton. La lista
  // de TVs y la conexion las lleva el panel (`showCastSheet`).
  bool _castConnected = RemotePlayback.active.value != null;

  final ValueNotifier<int?> _nextEpisodeCountdown = ValueNotifier(null);
  final ValueNotifier<bool> _creditsMode = ValueNotifier(false);
  final ValueNotifier<bool> _playbackEnded = ValueNotifier(false);
  final GithubSubtitleRepository _githubSubtitles = GithubSubtitleRepository();
  final OpenSubtitlesRepository _openSubtitles = OpenSubtitlesRepository();

  bool _wasBuffering = false;
  DateTime? _bufferingStartTime;
  Duration? _lastObservedPosition;
  int _stallTicks = 0;
  bool _stallReported = false;
  bool _autoNextCancelled = false;
  bool _advancingEpisode = false;
  int _lastProgressSecond = -1;
  final PrerollSession _prerollSession = PrerollSession();
  List<SkipInterval> _skipIntervals = const [];
  // Posicion (ms) que este canal debe reanudar tras inicializar el video.
  // Se consume en el primer tick de progreso para no pisar el seek con un
  // reporte de posicion 0 del reproductor recien montado.
  int _resumePositionMs = 0;
  bool _resumeApplied = false;

  final Map<int, Channel> _hydratedAnimeChannels = {};

  Channel get _currentChannel =>
      _hydratedAnimeChannels[_idx] ?? widget.allChannels[_idx];

  Future<Channel> _ensureAnime1vEpisodeHydrated(Channel ch) async {
    final cached = _hydratedAnimeChannels[_idx];
    if (cached != null && cached.url == ch.url && cached.servers.isNotEmpty) {
      return cached;
    }
    if (!Anime1vService.isAnime1vEpisodeUrl(ch.url) || ch.servers.isNotEmpty) {
      return ch;
    }
    if (mounted) {
      setState(() {
        _loading = true;
        _err = null;
      });
    }
    final hydrated =
        await (widget.hydrateAnimeEpisode?.call(ch) ??
            Anime1vService.instance.hydrateEpisodeChannel(ch));
    if (hydrated.servers.isNotEmpty &&
        _idx < widget.allChannels.length &&
        widget.allChannels[_idx].url == hydrated.url) {
      _hydratedAnimeChannels[_idx] = hydrated;
    }
    return hydrated;
  }

  bool get _isLive => _currentChannel.type == MediaType.live;
  bool get _isSeriesEpisode => _currentChannel.type == MediaType.series;
  bool get _hasNextEpisode =>
      _isSeriesEpisode && _idx + 1 < widget.allChannels.length;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
    }
    if (widget.initialIndex != null &&
        widget.initialIndex! >= 0 &&
        widget.initialIndex! < widget.allChannels.length) {
      _idx = widget.initialIndex!;
    } else {
      _idx = widget.allChannels.indexWhere((c) => c.url == widget.channel.url);
      if (_idx < 0) _idx = 0;
    }
    // Aplicar la orientacion sincronicamente en initState (como estaba antes)
    // no se sostenia de forma confiable en algunos equipos Android: la ruta
    // todavia esta a mitad de transicion cuando se pide el cambio, y una vez
    // termina de montarse Android vuelve a evaluar la orientacion "libre" de
    // la app. Pidiendolo otra vez despues del primer frame (mismo momento en
    // que ya arranca la reproduccion) es lo que de verdad se queda fijo.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _applyOrientationLock();
      unawaited(_startInitialPlayback());
      unawaited(_initializeCast());
    });
    _subtitleStyle = SubtitleStyle.load();
    _applyOrientationLock();
  }

  void _applyOrientationLock() {
    final landscape =
        widget.forceLandscape ||
        StorageService.getSetting('forceLandscape', defaultValue: false) ==
            true;
    _landscape = landscape;
    if (landscape) {
      _forcedLandscape = true;
      unawaited(
        SystemChrome.setPreferredOrientations(
          hourTvPlayerOrientations(forceLandscape: true),
        ),
      );
    } else {
      // Sin esto, el reproductor se quedaba con la preferencia global de la
      // app (portrait+landscape), asi que giraba solo segun como estuviera
      // sostenido el telefono en vez de abrir siempre vertical. "Forzar
      // horizontal" (arriba) sigue siendo el escape hatch para quien
      // realmente quiera ver todo en horizontal.
      _forcedPortrait = true;
      unawaited(
        SystemChrome.setPreferredOrientations(
          hourTvPlayerOrientations(forceLandscape: false),
        ),
      );
    }
  }

  Future<void> _startInitialPlayback() async {
    await _playChannel(widget.allChannels[_idx], streamUrl: widget.initialUrl);
  }

  Future<void> _playChannel(Channel channel, {String? streamUrl}) async {
    if (_prerollSession.takeIfNeeded(channel)) {
      await AdService.showPreroll(context, channel);
    }
    if (!mounted) return;
    await StorageService.saveRecent(channel);
    if (!mounted) return;
    unawaited(_loadSkipIntervals(channel));
    await _init(channel, streamUrl: streamUrl);
  }

  Future<void> _loadSkipIntervals(Channel channel) async {
    _skipIntervals = const [];
    if (channel.type != MediaType.series) return;
    final episodeNum = channel.episodeNumberOr(0);
    if (episodeNum <= 0) return;
    final store = ContentStore.instance;
    // Find anilistId from any XtreamSeries whose episodes match this channel.
    final allSeries = [...store.series, ...store.animeApiSeries];
    for (final s in allSeries) {
      if (s.anilistId == null) continue;
      final episodes = s.episodes;
      if (episodes == null) continue;
      final match = episodes.any((ep) =>
          ep.tvgId == channel.tvgId ||
          ep.url == channel.url ||
          ep.catalogTitleId == channel.catalogTitleId);
      if (!match && s.name != channel.name) continue;
      final intervals = await IntroSkipService.instance.getAnimeSkips(
        anilistId: s.anilistId!,
        episode: episodeNum,
      );
      if (intervals.isNotEmpty && mounted) {
        setState(() => _skipIntervals = intervals);
      }
      return;
    }
  }

  /// Reanudacion estilo Netflix. Se llama con el controller YA inicializado
  /// (duracion real conocida). Desde "Continuar viendo" (`resumePlayback`)
  /// o al cambiar de episodio (`_chg`) reanuda directo; en cualquier otra
  /// entrada muestra la decision "Continuar desde X / Reproducir desde el inicio".
  Future<void> _maybeResume(
    Channel ch, {
    required VideoPlayerController controller,
    bool autoResume = false,
  }) async {
    final isSeries = ch.type == MediaType.series || ch.forcedType == 'series';
    final offer = resumeOfferFor(
      ch,
      autoResume: autoResume || widget.resumePlayback || isSeries,
    );
    if (offer == null) {
      _resumePositionMs = 0;
      _resumeApplied = true;
      return;
    }
    if (offer.autoResume) {
      await _applyResume(offer.positionMs);
      return;
    }
    if (!mounted) return;
    final position = await showHourTvPlayerDialog<int>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _hourSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          '¿Continuar viendo?',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900),
        ),
        content: Text(
          'Guardaste este título hasta ${formatResumeClock(offer.positionMs)}.',
          style: const TextStyle(color: _hourMuted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(0),
            child: const Text('Reproducir desde el inicio'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _hourRed,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(offer.positionMs),
            child: Text(offer.label),
          ),
        ],
      ),
    );
    if (position != null && position > 0) {
      await _applyResume(position);
    } else {
      _resumePositionMs = 0;
      _resumeApplied = true;
      // "Desde el inicio": se guarda 0 para no volver a preguntar en esta
      // sesion del titulo (el usuario ya decidio).
      await PlaybackProgress.save(
        ch,
        positionMs: 0,
        durationMs: controller.value.duration.inMilliseconds,
      );
    }
  }

  Future<void> _applyResume(int positionMs) async {
    final controller = _vc;
    if (positionMs <= 0 || controller == null) {
      _resumePositionMs = 0;
      _resumeApplied = true;
      return;
    }
    final duration = controller.value.duration;
    // Si el stream cambio de duracion (otra version del video), no saltar
    // mas alla del final.
    final target =
        duration > Duration.zero && positionMs > duration.inMilliseconds
        ? (duration.inMilliseconds - 5000).clamp(0, duration.inMilliseconds)
        : positionMs;
    _resumePositionMs = target;
    await controller.seekTo(Duration(milliseconds: target));
    // Conservar el seek aplicado aunque el backend emita después un tick
    // atrasado en cero; un cambio de motor debe reanudar en este punto.
    _lastStablePosition = Duration(milliseconds: target);
    _lastStableDuration = duration;
    _resumeApplied = true;
    _showChromeControls();
  }

  void _resetEpisodeUi() {
    _autoNextCancelled = false;
    _lastProgressSecond = -1;
    _nextEpisodeCountdown.value = null;
    _creditsMode.value = false;
    _playbackEnded.value = false;
    // Cada episodio/fuente arranca sin reanudacion pendiente: la posicion
    // se pide en _init para el canal que corresponda.
    _resumePositionMs = 0;
    _resumeApplied = false;
  }

  void _onVideoProgress() {
    final controller = _vc;
    if (controller == null) return;
    final playback = controller.value;
    if (!_handoffReady.value &&
        !_loading &&
        _resumeApplied &&
        playback.isInitialized &&
        playback.isPlaying &&
        !playback.isBuffering &&
        !playback.hasError &&
        playback.position > _handoffStartPosition) {
      _handoffReady.value = true;
      _recoveryTimer?.cancel();
      _recoveryTimer = null;
      _recoveryAttempt = 0;
      final activeSource = _selectedServerUrl ?? _activeServerUrl;
      if (activeSource != null) {
        unawaited(
          PlaybackServerPreference.rememberSuccess(
            _currentChannel,
            activeSource,
          ),
        );
      }
      final plan = _sourcePlan;
      final sourcePosition = plan == null
          ? ''
          : ' server=${plan.currentIndex + 1}/${plan.sources.length}';
      debugPrint('[PLAYER] handoff_playback_ready$sourcePosition');
    }
    // HLS adaptativo arranca en la calidad baja (p. ej. 480x360, 4:3) y
    // luego sube (1280x720, 16:9): la caja del video debe seguir la
    // proporción real o la imagen queda estirada.
    final ar = controller.value.aspectRatio;
    if (ar > 0 && (ar - _videoAr).abs() > .01) {
      _videoAr = ar;
      debugPrint(
        '[PLAYER] video_size ${controller.value.size.width.round()}x'
        '${controller.value.size.height.round()} ar=${ar.toStringAsFixed(2)}',
      );
      if (mounted) setState(() {});
    }
    if (controller.value.hasError) {
      debugPrint(
        '[PLAYER] playback_error detail='
        '${_safePlaybackDiagnostic(controller.value.errorDescription)}',
      );
      _handlePlaybackError(controller);
      return;
    }
    final stableValue = controller.value;
    final staleResumeTick =
        _resumePositionMs > 0 &&
        stableValue.position < Duration(milliseconds: _resumePositionMs - 3000);
    if (stableValue.isInitialized &&
        stableValue.duration > Duration.zero &&
        !staleResumeTick) {
      _lastStablePosition = stableValue.position;
      _lastStableDuration = stableValue.duration;
    }
    if (!controller.value.isInitialized || _isLive || !_resumeApplied) {
      return;
    }
    final value = controller.value;
    final duration = value.duration;
    if (duration <= Duration.zero) return;

    // Detección y registro de buffering sin reconstruir toda la pantalla
    final isBuffering = value.isBuffering;
    if (isBuffering != _wasBuffering) {
      _wasBuffering = isBuffering;
      if (isBuffering) {
        _bufferingStartTime = DateTime.now();
        debugPrint('[PLAYER] buffering_start');
      } else {
        if (_bufferingStartTime != null) {
          debugPrint('[PLAYER] buffering_end');
          _bufferingStartTime = null;
        }
      }
    }

    // Detección de atascamiento en reproducción (stall)
    if (value.isPlaying && !isBuffering && !value.isCompleted) {
      if (_lastObservedPosition == value.position) {
        _stallTicks++;
        if (_stallTicks >= 3 && !_stallReported) {
          _stallReported = true;
          debugPrint('[PLAYER] position_stall');
        }
      } else {
        _lastObservedPosition = value.position;
        _stallTicks = 0;
        _stallReported = false;
      }
    }

    // Si se reanudó, ignorar ticks espurios previos a la posición de seek
    if (_resumePositionMs > 0 &&
        value.position < Duration(milliseconds: _resumePositionMs - 3000)) {
      return;
    }

    final second = value.position.inSeconds;
    if (second == _lastProgressSecond && !value.isCompleted) return;
    _lastProgressSecond = second;

    final remaining = duration - value.position;
    final completed =
        value.isCompleted || remaining <= const Duration(milliseconds: 450);
    // Progreso real para "Continuar viendo": cada ~10s, y siempre al terminar
    // (asi el titulo sale de la fila en vez de quedar marcado a medias).
    if (completed || second % 10 == 0) {
      final fraction = (value.position.inMilliseconds / duration.inMilliseconds)
          .clamp(0.0, 1.0);
      if (fraction > 0.001) {
        unawaited(
          savePlaybackPosition(
            _currentChannel,
            positionMs: value.position.inMilliseconds,
            durationMs: duration.inMilliseconds,
          ),
        );
      }
    }
    if (completed) {
      _nextEpisodeCountdown.value = null;
      _creditsMode.value = false;
      if (!_advancingEpisode && !_playbackEnded.value) {
        _playbackEnded.value = true;
        _chromeTimer?.cancel();
        if (mounted && _chromeVisible) {
          setState(() => _chromeVisible = false);
        }
      }
      return;
    }

    if (_hasNextEpisode &&
        !_autoNextCancelled &&
        value.position >= const Duration(seconds: 30) &&
        remaining <= const Duration(seconds: 15)) {
      final seconds = (remaining.inMilliseconds / 1000).ceil().clamp(1, 15);
      _nextEpisodeCountdown.value = seconds;
      _creditsMode.value = true;
      if (remaining <= const Duration(seconds: 1) && !_advancingEpisode) {
        unawaited(_playNextEpisode());
      }
      return;
    }

    if (_nextEpisodeCountdown.value != null) {
      _nextEpisodeCountdown.value = null;
      _creditsMode.value = false;
    }
  }

  Future<void> _playNextEpisode() async {
    if (!_hasNextEpisode || _advancingEpisode) return;
    _advancingEpisode = true;
    _nextEpisodeCountdown.value = null;
    _creditsMode.value = false;
    _playbackEnded.value = false;
    try {
      await _chg(1);
    } finally {
      _advancingEpisode = false;
    }
  }

  void _cancelAutoNext() {
    _autoNextCancelled = true;
    _nextEpisodeCountdown.value = null;
    _creditsMode.value = false;
  }

  Future<void> _replayCurrent() async {
    final controller = _vc;
    if (controller == null || !controller.value.isInitialized) return;
    _resetEpisodeUi();
    await controller.seekTo(Duration.zero);
    await controller.play();
    _showChromeControls();
  }

  Future<void> _skipToEnd(SkipInterval interval) async {
    final controller = _vc;
    if (controller == null || !controller.value.isInitialized) return;
    final duration = controller.value.duration;
    final target = interval.endDuration;
    await controller.seekTo(duration > target ? target : duration);
    _showChromeControls();
  }

  Future<void> _skipEstimatedIntro() async {
    final controller = _vc;
    if (controller == null || !controller.value.isInitialized) return;
    const introEnd = Duration(seconds: 85);
    final duration = controller.value.duration;
    final target = duration > introEnd ? introEnd : duration;
    await controller.seekTo(target);
    _showChromeControls();
  }

  ExtractionRequest? _extractionRequest;
  Future<void>? _pendingNativeTeardown;
  ({VideoPlayerController controller, Future<void> operation})?
  _pendingAutoplay;

  Future<void> _closeNativeSession(
    VideoPlayerController? controller,
    Future<void> Function()? release,
  ) {
    final autoplay = _pendingAutoplay;
    final pendingPlay = identical(autoplay?.controller, controller)
        ? autoplay?.operation
        : null;
    Future<void> closeNow() async {
      try {
        // video_player starts its progress timer after its platform play call
        // returns. Wait for that call before dispose cancels the timer, or a
        // late play completion can recreate it after the screen has closed.
        try {
          await pendingPlay;
        } catch (_) {
          // An unsuccessful play still needs decoder and session cleanup.
        }
        await controller?.dispose();
      } catch (_) {
        debugPrint('[PLAYER] native_session_close_failed');
      } finally {
        try {
          await release?.call();
        } catch (_) {
          debugPrint('[PLAYER] stream_session_close_failed');
        }
      }
    }

    final pending = _pendingNativeTeardown;
    final closing = pending == null
        ? closeNow()
        : pending.then((_) => closeNow());
    _pendingNativeTeardown = closing;
    unawaited(
      closing.then((_) {
        if (identical(_pendingNativeTeardown, closing)) {
          _pendingNativeTeardown = null;
        }
      }),
    );
    return closing;
  }

  Future<void> _init(
    Channel ch, {
    String? streamUrl,
    bool isFallbackAttempt = false,
    PlaybackEngineBackend engine = PlaybackEngineBackend.media3,
    Duration? resumePosition,
    double? resumeSpeed,
    // Cambio de calidad: URL ya resuelta, sin volver a extraer el embed.
    ({String url, Map<String, String> headers})? direct,
  }) async {
    var requestedUrl = streamUrl ?? ch.url;
    _startupProgressWatchdog.cancel();
    _recoveryTimer?.cancel();
    _recoveryTimer = null;
    final generation = ++_playbackGeneration;
    _extractionRequest?.cancel();
    final extractionRequest = ExtractionRequest();
    _extractionRequest = extractionRequest;
    _handoffReady.value = false;
    _handoffStartPosition = Duration.zero;
    bool current() => mounted && generation == _playbackGeneration;
    ResolvedStream? xuperResolved;
    if (!isFallbackAttempt) {
      ch = await _ensureAnime1vEpisodeHydrated(ch);
      if (!current()) return;
      _sourcePlan = PlaybackSourcePlan.forChannel(
        ch,
        preferredUrl: direct == null ? streamUrl : _activeServerUrl,
        preferredServerKey: PlaybackServerPreference.preferredServerKey(ch),
      );
    }
    var targetUrl = direct != null
        ? (_activeServerUrl ?? requestedUrl)
        : isFallbackAttempt
        ? requestedUrl
        : (_sourcePlan?.current ?? requestedUrl);
    final selectedServerUrl = direct != null
        ? (_selectedServerUrl ?? targetUrl)
        : targetUrl;
    if (direct == null && XuperMovieZoneService.isInternalUrl(targetUrl)) {
      try {
        xuperResolved = await XuperMovieZoneService.resolveInternalUrl(
          targetUrl,
          request: extractionRequest,
        );
      } catch (error) {
        if (!current()) return;
        if (await _tryFallback(ch, selectedServerUrl)) return;
        setState(() {
          _loading = false;
          _err = 'No se pudo resolver esta fuente.';
        });
        return;
      }
      if (!current()) {
        await xuperResolved.release?.call();
        return;
      }
      targetUrl = xuperResolved.url;
    }
    final sourcePosition = _sourcePlan == null
        ? ''
        : ' server=${_sourcePlan!.currentIndex + 1}/${_sourcePlan!.sources.length}';
    debugPrint(
      '[PLAYER] init$sourcePosition host=${Uri.tryParse(targetUrl)?.host}',
    );
    if (targetUrl.startsWith('catalog://') ||
        ch.url.startsWith('catalog://') ||
        targetUrl.startsWith('anime1v://')) {
      setState(() {
        _loading = false;
        _err =
            'Error de catálogo: el canal no fue hidratado antes de reproducir.';
      });
      return;
    }
    _recoveringFromPlaybackError = false;
    _activePlaybackEngine = engine;
    _lastStablePosition = resumePosition ?? Duration.zero;
    _lastStableDuration = Duration.zero;
    _lastStableSpeed = resumeSpeed ?? 1;
    _resetEpisodeUi();
    if (resumePosition != null) {
      _resumePositionMs = resumePosition.inMilliseconds;
      _resumeApplied = false;
    }
    setState(() {
      _handoffStarted = true;
      _loading = true;
      _err = null;
      _activeServerUrl = targetUrl;
      _selectedServerUrl = selectedServerUrl;
    });
    if (_vc != null) {
      debugPrint('[PLAYER] controller_replaced');
    }
    _wasBuffering = false;
    final previousController = _vc;
    final previousRelease = direct == null ? _releaseResolvedStream : null;
    if (direct == null) _releaseResolvedStream = null;
    _vc?.removeListener(_onVideoProgress);
    _cc?.dispose();
    _cc = null;
    _vc = null;
    // A local HLS bridge must outlive decoder teardown. Quality changes and
    // Media3 -> mpv fallback reuse the same resolved session.
    final pendingTeardown = _pendingNativeTeardown;
    if (previousController != null ||
        previousRelease != null ||
        _releaseResolvedStream != null ||
        pendingTeardown != null) {
      final closing = previousController != null || previousRelease != null
          ? _closeNativeSession(previousController, previousRelease)
          : (pendingTeardown ?? Future<void>.value());
      if (previousRelease != null ||
          _releaseResolvedStream != null ||
          pendingTeardown != null) {
        await closing;
      } else {
        unawaited(closing);
      }
    }
    if (!current()) return;
    if (xuperResolved != null) {
      _releaseResolvedStream = xuperResolved.release;
    }
    // D.E: avanzar epoch para invalidar descargas en vuelo del vídeo anterior
    _subtitleController.advanceEpoch();
    final subtitleGeneration = ++_subtitleDiscoveryGeneration;
    _availableSubtitles = const [];
    _selectedSubtitle = HourTvSubtitleTrack.off;
    if (direct == null) {
      _hlsMasterUrl = null;
      _hlsVariants = const [];
      _qualityHeight = null;
    }
    try {
      var playUrl = direct?.url ?? targetUrl;
      VideoFormat? resolvedFormatHint = xuperResolved?.formatHint;
      var resolvedSubtitleTracks =
          xuperResolved?.subtitleTracks ?? const <HourTvSubtitleTrack>[];
      Map<String, String> playHeaders =
          direct?.headers ??
          xuperResolved?.headers ??
          (ch.userAgent?.isNotEmpty == true
              ? {'User-Agent': ch.userAgent!}
              : const {});
      // VOD cuyo servidor es una pagina embed (streamwish, vidhide, dood...):
      // como Xuper, se intenta extraer el .m3u8/.mp4 directo y reproducirlo
      // nativo en ExoPlayer con su Referer. En Vivo nunca entra aqui.
      if (direct == null && OpenPlayerService.isEmbed(targetUrl)) {
        final resolver = OpenPlayerNativeResolver();
        final resolved = await resolver.resolve(
          targetUrl,
          request: extractionRequest,
        );
        if (!current()) {
          await resolved.release?.call();
          return;
        }
        _releaseResolvedStream = resolved.release;
        playUrl = resolved.url;
        playHeaders = resolved.headers;
        resolvedFormatHint = resolved.formatHint;
        resolvedSubtitleTracks = resolved.subtitleTracks;
      } else if (direct == null &&
          TemporaryPlaybackLinks.instance.manages(targetUrl)) {
        final ticket = await TemporaryPlaybackLinks.instance.resolve(targetUrl);
        if (!current()) return;
        playUrl = ticket.url;
        playHeaders = ticket.headers;
        resolvedFormatHint = ticket.format == 'hls' ? VideoFormat.hls : null;
      } else if (direct == null &&
          ch.type != MediaType.live &&
          (Anime1vService.isAnime1vChannel(ch) ||
              isEmbedStreamUrl(targetUrl))) {
        ResolvedStream? animeResolved;
        if (Anime1vService.isAnime1vChannel(ch)) {
          animeResolved =
              await (widget.resolveAnimeEmbed?.call(targetUrl) ??
                  Anime1vService.instance.resolveEmbed(targetUrl));
          if (!current()) {
            await animeResolved?.release?.call();
            return;
          }
        }
        if (animeResolved != null) {
          _releaseResolvedStream = animeResolved.release;
          playUrl = animeResolved.url;
          playHeaders = animeResolved.headers;
          resolvedFormatHint = animeResolved.formatHint;
          resolvedSubtitleTracks = animeResolved.subtitleTracks;
        } else if (isEmbedStreamUrl(targetUrl)) {
          final resolution =
              await (widget.resolveEmbed?.call(targetUrl, extractionRequest) ??
                  EmbedResolver.resolveForPlayback(
                    targetUrl,
                    request: extractionRequest,
                  ));
          final resolved = resolution.stream;
          if (!current()) {
            await resolved?.release?.call();
            return;
          }
          if (resolved != null) {
            _releaseResolvedStream = resolved.release;
            playUrl = resolved.url;
            playHeaders = resolved.headers;
            resolvedFormatHint = resolved.formatHint;
            resolvedSubtitleTracks = resolved.subtitleTracks;
          } else {
            // Preserve automatic mirror fallback, always with native playback.
            if (await _tryFallback(ch, selectedServerUrl)) return;
            // A transient resolver/network failure may recover automatically.
            // A recognized provider with no native stream is terminal for this
            // source: don't poll the same embed forever while the network is up.
            _resolvedPlaybackUrl = null;
            if (resolution.retryableFailure) {
              _schedulePlaybackRecovery(ch);
            } else {
              debugPrint('[PLAYER] source_unavailable reason=embed_unresolved');
              _recoveringFromPlaybackError = false;
              setState(() {
                _loading = false;
                _err = 'No se pudo iniciar esta fuente. Prueba otro servidor.';
              });
            }
            return;
          }
        } else {
          if (await _tryFallback(ch, selectedServerUrl)) return;
          _resolvedPlaybackUrl = null;
          _recoveringFromPlaybackError = false;
          setState(() {
            _loading = false;
            _err = 'No se pudo iniciar esta fuente. Prueba otro servidor.';
          });
          return;
        }
      }
      if (playUrl.startsWith('archive:')) {
        final resolved = await ArchiveService.resolveStream(playUrl);
        if (!current()) return;
        if (resolved == null) {
          if (!mounted) return;
          if (await _tryFallback(ch, selectedServerUrl)) return;
          _schedulePlaybackRecovery(ch);
          return;
        }
        playUrl = resolved;
      } else if (playUrl.startsWith('stalker:')) {
        final resolved = await StalkerService.resolveStream(playUrl);
        if (!current()) return;
        if (resolved == null) {
          if (!mounted) return;
          if (await _tryFallback(ch, selectedServerUrl)) return;
          _schedulePlaybackRecovery(ch);
          return;
        }
        playUrl = resolved;
      }
      _resolvedPlaybackUrl = playUrl;
      _playHeaders = playHeaders;
      if (direct == null) _hlsMasterUrl = playUrl;
      debugPrint('[PLAYER] initialize_start');
      if (!current()) return;
      final initializingController = VideoPlayerController.networkUrl(
        Uri.parse(playUrl),
        formatHint:
            resolvedFormatHint ?? videoFormatHintFor(Uri.parse(playUrl)),
        httpHeaders: playHeaders,
        viewType: defaultTargetPlatform == TargetPlatform.android
            ? VideoViewType.platformView
            : VideoViewType.textureView,
      );
      _vc = initializingController;
      if (engine == PlaybackEngineBackend.mpv &&
          defaultTargetPlatform == TargetPlatform.android &&
          mounted) {
        // libmpv requires its Android video output before opening a source.
        // Mount VideoPlayer behind the loading surface first; otherwise
        // initialize() waits for metadata while the app waits for initialize()
        // before mounting the output.
        setState(() {});
        await WidgetsBinding.instance.endOfFrame;
        if (!current()) return;
      }
      await PlaybackEnginePlatformRouter.initializeController(
        engine,
        initializingController.initialize,
        isLive: ch.type == MediaType.live,
      ).timeout(
        Duration(seconds: OpenPlayerService.isEmbed(targetUrl) ? 30 : 12),
      );
      if (!current()) return;
      debugPrint('[PLAYER] initialize_done');
      unawaited(
        _discoverSubtitles(
          ch,
          // Sobre una variante no hay pistas: se buscan en el maestro.
          activeUrl: Uri.parse(_hlsMasterUrl ?? playUrl),
          selectedServerUrl: selectedServerUrl,
          headers: playHeaders,
          initialTracks: resolvedSubtitleTracks,
          generation: subtitleGeneration,
          controller: _vc!,
        ),
      );
      unawaited(_applyPreferredAudioLanguage(_vc!));
      _cc = ChewieController(
        videoPlayerController: _vc!,
        autoPlay: false,
        looping: false,
        allowFullScreen: true,
        allowMuting: true,
        // Controles propios (chrome custom) hacen todo: play/pausa, seek,
        // progreso, gestos. Los de Chewie eran redundantes y repintaban una
        // segunda barra sobre la textura de video -> micro-trabas en TV Box.
        showControls: false,
        placeholder: Container(
          color: Colors.black,
          child: Center(child: _lg(ch)),
        ),
        errorBuilder: (_, m) => Center(
          child: Text(m, style: const TextStyle(color: Colors.white)),
        ),
        materialProgressColors: ChewieProgressColors(
          playedColor: _hourRed,
          handleColor: _hourRed,
          backgroundColor: _hourSurface,
          bufferedColor: _hourMuted,
        ),
      );
      final activeController = _vc!;
      activeController.addListener(_onVideoProgress);
      setState(() {
        _loading = false;
        _err = null;
      });

      // Reanudacion estilo Netflix: tras inicializar (la duracion real ya
      // es conocida), se recupera la posicion guardada y se aplica seekTo ANTES
      // de reproducir. Desde "Continuar viendo" reanuda directo; desde otra entrada
      // para peliculas se pregunta. El cambio de episodio (_chg) o mirror reanuda
      // directo sin repetir dialogo.
      final changingEpisode = !identical(ch, _currentChannel);
      if (resumePosition != null && !_isLive) {
        await _applyResume(resumePosition.inMilliseconds);
      } else {
        await _maybeResume(
          ch,
          controller: activeController,
          autoResume: changingEpisode || isFallbackAttempt || _isSeriesEpisode,
        );
      }
      if (!current()) return;
      _handoffStartPosition = activeController.value.position;

      // Los canales se sintonizan siempre: no ofrecen pausa ni inicio manual.
      // La preferencia de reproducción automática se conserva para VOD.
      final autoPlay =
          _isLive ||
          StorageService.getSetting('autoPlay', defaultValue: true) == true;
      if (autoPlay && mounted && identical(_vc, activeController)) {
        if (ch.type != MediaType.live) {
          _armStartupProgressWatchdog(
            ch: ch,
            sourceUrl: selectedServerUrl,
            controller: activeController,
            generation: generation,
          );
        }
        final playOperation = activeController.play();
        _pendingAutoplay = (
          controller: activeController,
          operation: playOperation,
        );
        try {
          await playOperation;
        } finally {
          if (identical(_pendingAutoplay?.operation, playOperation)) {
            _pendingAutoplay = null;
          }
        }
      }
      // Arranca el auto-ocultado: sin esto, la barra de arriba y las flechas
      // laterales se quedaban visibles para siempre al entrar a una peli.
      if (!current()) return;
      _showChromeControls();
    } catch (e) {
      if (!current()) return;
      debugPrint('[PLAYER] playback_error');
      if (await _tryMpvFallback(ch, targetUrl, e)) return;
      if (await _tryFallback(ch, selectedServerUrl)) return;
      debugPrint('[PLAYER] source_cycle_exhausted');
      _schedulePlaybackRecovery(ch);
    }
  }

  void _armStartupProgressWatchdog({
    required Channel ch,
    required String sourceUrl,
    required VideoPlayerController controller,
    required int generation,
  }) {
    final startPosition = _handoffStartPosition;
    _startupProgressWatchdog.arm(
      timeout: const Duration(seconds: 10),
      shouldFallback: () {
        if (!mounted ||
            generation != _playbackGeneration ||
            !identical(_vc, controller)) {
          return false;
        }
        final value = controller.value;
        if (!value.isInitialized || !value.isPlaying || value.hasError) {
          return false;
        }
        final requiredProgress =
            value.duration > Duration.zero &&
                value.duration < const Duration(seconds: 4)
            ? Duration(milliseconds: value.duration.inMilliseconds ~/ 2)
            : const Duration(seconds: 2);
        return value.position - startPosition < requiredProgress;
      },
      onTimeout: () {
        if (!mounted ||
            generation != _playbackGeneration ||
            !identical(_vc, controller) ||
            _recoveringFromPlaybackError) {
          return;
        }
        final index = _sourcePlan?.currentIndex;
        final count = _sourcePlan?.sources.length;
        final sourcePosition = index == null || count == null
            ? ''
            : ' server=${index + 1}/$count';
        debugPrint('[PLAYER] startup_progress_timeout$sourcePosition');
        _recoveringFromPlaybackError = true;
        unawaited(() async {
          if (await _tryFallback(ch, sourceUrl)) return;
          if (!mounted || generation != _playbackGeneration) return;
          _schedulePlaybackRecovery(ch);
        }());
      },
    );
  }

  Future<void> _discoverSubtitles(
    Channel channel, {
    required Uri activeUrl,
    required String selectedServerUrl,
    required Map<String, String> headers,
    List<HourTvSubtitleTrack> initialTracks = const [],
    required int generation,
    required VideoPlayerController controller,
  }) async {
    debugPrint('[PLAYER] subtitle_discovery_start');
    final tracks = await _subtitleDiscovery.discover(
      channel: channel,
      activeUrl: activeUrl,
      selectedServerUrl: selectedServerUrl,
      activeHeaders: headers,
      onManifest: (manifest) {
        if (!mounted || generation != _subtitleDiscoveryGeneration) return;
        _hlsVariants = parseHlsVariants(manifest, activeUrl);
      },
    );
    if (!mounted ||
        generation != _subtitleDiscoveryGeneration ||
        !identical(_vc, controller)) {
      return;
    }
    final combinedTracks = <HourTvSubtitleTrack>[];
    final seenTrackKeys = <String>{};
    for (final track in [...initialTracks, ...tracks]) {
      final key = track.url?.trim().toLowerCase() ?? track.id;
      if (key.isNotEmpty && seenTrackKeys.add(key)) combinedTracks.add(track);
    }
    setState(() => _availableSubtitles = combinedTracks);

    // Repositorio hourtv-subtitles: español por TMDB id (películas) o por
    // id de la serie en el catálogo (episodios).
    try {
      final ghTracks = await _githubSubtitles.findFor(channel);

      if (mounted &&
          generation == _subtitleDiscoveryGeneration &&
          identical(_vc, controller) &&
          ghTracks.isNotEmpty) {
        final existingUrls = combinedTracks
            .map((t) => t.url?.trim().toLowerCase())
            .whereType<String>()
            .toSet();

        for (final track in ghTracks) {
          final clean = track.url?.trim().toLowerCase();
          if (clean != null && !existingUrls.contains(clean)) {
            existingUrls.add(clean);
            combinedTracks.add(track);
          }
        }
        setState(() => _availableSubtitles = List.unmodifiable(combinedTracks));
      }
    } catch (_) {}

    // Consulta en segundo plano a OpenSubtitles.com (API oficial v1)
    try {
      final identity = subtitleIdentity(channel, ContentStore.instance.series);

      final osTracks = await _openSubtitles.searchSubtitles(
        title: identity.title,
        year: channel.year,
        season: identity.season,
        episode: identity.episode,
        tmdbId: identity.tmdbId,
        imdbId: identity.imdbId,
        languages: const ['es', 'en'],
      );

      if (mounted &&
          generation == _subtitleDiscoveryGeneration &&
          identical(_vc, controller) &&
          osTracks.isNotEmpty) {
        final existingUrls = combinedTracks
            .map((t) => t.url?.trim().toLowerCase())
            .whereType<String>()
            .toSet();

        for (final track in osTracks) {
          final clean = track.url?.trim().toLowerCase();
          if (clean != null && !existingUrls.contains(clean)) {
            existingUrls.add(clean);
            combinedTracks.add(track);
            final content = _openSubtitles.getDownloadedContent(track.id);
            if (content != null) {
              _subtitleController.registerPreloadedCaption(
                track: track,
                content: content,
              );
            }
          }
        }
        setState(() => _availableSubtitles = List.unmodifiable(combinedTracks));
      }
    } catch (_) {}

    debugPrint('[PLAYER] subtitle_discovery_done');

    final mode = StorageService.getSetting(
      'preferredSubtitleMode',
      defaultValue: 'auto',
    ).toString();
    // 'auto': solo si el audio no es del idioma preferido; 'always' (o
    // 'manual', elegido en el menú): siempre que haya; 'off': nunca.
    if (mode == 'off' || combinedTracks.isEmpty) return;
    final preferred = StorageService.getSetting(
      'preferredSubtitleLanguage',
      defaultValue: 'es',
    ).toString();
    // Subtítulos en el mismo idioma que el audio (película doblada al
    // latino) solo estorban: ahí quedan disponibles en el menú, apagados.
    if (mode == 'auto' &&
        await _audioLanguage(channel, controller) == preferred) {
      return;
    }
    final automatic = SubtitleController.resolveAutomaticTrack(
      tracks: combinedTracks,
      profileLanguage: preferred,
    );
    if (automatic.id != 'off') await _applySubtitleTrack(automatic);
  }

  /// Idioma del audio ('es', 'en'...) según el servidor o las pistas del
  /// video. Casi todas las fuentes vienen sin idioma: si no se sabe, se
  /// asume español (el catálogo es mayormente doblado).
  Future<String> _audioLanguage(
    Channel channel,
    VideoPlayerController controller,
  ) async {
    final server = channel.servers
        .where((s) => s.url == (_selectedServerUrl ?? _activeServerUrl))
        .firstOrNull;
    final label = (server?.language ?? '').toLowerCase();
    if (label.contains('sub') ||
        label.startsWith('en') ||
        label.contains('ingl')) {
      return 'en';
    }
    if (label.startsWith('es') ||
        label.contains('espa') ||
        label.contains('latin') ||
        label.contains('castell')) {
      return 'es';
    }
    try {
      if (controller.isAudioTrackSupportAvailable()) {
        final languages = [
          for (final t in await controller.getAudioTracks())
            (t.language ?? '').toLowerCase(),
        ];
        if (languages.any((l) => l.startsWith('es') || l.startsWith('spa'))) {
          return 'es';
        }
        final known = languages.where((l) => l.isNotEmpty && l != 'und');
        if (known.isNotEmpty) return known.first.substring(0, 2);
      }
    } catch (_) {}
    return 'es';
  }

  /// Si `failedUrl` es la fuente activa del plan y quedan mirrors por probar,
  /// reintenta con el siguiente sin repetir preroll ni volver a contar la
  /// reproduccion (no pasa por `_playChannel`). Devuelve true si se lanzo un
  /// reintento, false si no habia plan/mirrors y el llamador debe mostrar error.
  Future<bool> _tryFallback(Channel ch, String failedUrl) async {
    final plan = _sourcePlan;
    if (!mounted ||
        plan == null ||
        !plan.acceptsFailure(failedUrl, resolvedActiveUrl: _activeServerUrl) ||
        !plan.hasNext) {
      return false;
    }
    final nextUrl = plan.advance();
    if (nextUrl == null) return false;
    _persistFinalProgress();
    await _init(ch, streamUrl: nextUrl, isFallbackAttempt: true);
    return true;
  }

  /// Cambia de motor únicamente ante una incompatibilidad recuperable. Los
  /// fallos HTTP/red siguen por el plan de mirrors; mpv no puede arreglar un
  /// stream rechazado ni convertir una página embed en una fuente multimedia.
  Future<bool> _tryMpvFallback(
    Channel ch,
    String failedUrl,
    Object? error,
  ) async {
    final reason = PlaybackEngineFallbackPolicy.reasonFor(error);
    final resolvedUrl = _resolvedPlaybackUrl;
    if (!mounted ||
        _activePlaybackEngine != PlaybackEngineBackend.media3 ||
        !PlaybackEnginePlatformRouter.canUseMpv ||
        _activeServerUrl != failedUrl ||
        resolvedUrl == null ||
        reason == null) {
      return false;
    }

    final headers = Map<String, String>.of(_playHeaders);
    final position = _lastStableDuration > Duration.zero
        ? _lastStablePosition
        : null;
    final speed = _lastStableSpeed;
    debugPrint('[PLAYER] native_engine_fallback reason=${reason.name}');
    _persistFinalProgress();
    await _init(
      ch,
      streamUrl: failedUrl,
      isFallbackAttempt: true,
      engine: PlaybackEngineBackend.mpv,
      resumePosition: position,
      resumeSpeed: speed,
      direct: (url: resolvedUrl, headers: headers),
    );
    return true;
  }

  /// Keeps the playback surface in its branded loading state after every
  /// known source has failed. Retries use bounded exponential backoff so a
  /// temporary Wi-Fi outage does not leak ExoPlayer errors or hammer servers.
  void _schedulePlaybackRecovery(Channel ch) {
    if (!mounted) return;
    _recoveryTimer?.cancel();
    _recoveryAttempt++;
    final seconds = switch (_recoveryAttempt) {
      1 => 2,
      2 => 4,
      3 => 8,
      4 => 16,
      _ => 30,
    };
    _recoveringFromPlaybackError = false;
    _handoffReady.value = false;
    setState(() {
      _loading = true;
      _err = null;
    });
    debugPrint(
      '[PLAYER] recovery_scheduled attempt=$_recoveryAttempt delay=${seconds}s',
    );
    _recoveryTimer = Timer(Duration(seconds: seconds), () {
      _recoveryTimer = null;
      if (!mounted) return;
      unawaited(_init(ch));
    });
  }

  /// Fuente ya reproduciendose que falla en caliente (stream caido, red
  /// interrumpida): intenta el siguiente mirror antes de rendirse.
  void _handlePlaybackError(VideoPlayerController controller) {
    if (_recoveringFromPlaybackError) return;
    final failedPlaybackUrl = _activeServerUrl;
    final failedSourceUrl = _selectedServerUrl ?? failedPlaybackUrl;
    if (failedPlaybackUrl == null || failedSourceUrl == null) return;
    _recoveringFromPlaybackError = true;
    unawaited(() async {
      if (await _tryMpvFallback(
        _currentChannel,
        failedPlaybackUrl,
        controller.value.errorDescription,
      )) {
        return;
      }
      final handled = await _tryFallback(_currentChannel, failedSourceUrl);
      if (!handled && mounted) {
        final detail = controller.value.errorDescription;
        debugPrint(
          '[PLAYER] source_cycle_exhausted detail='
          '${_safePlaybackDiagnostic(detail)}',
        );
        _schedulePlaybackRecovery(_currentChannel);
      }
    }());
  }

  Widget _lg(Channel ch) => ch.logo != null
      ? CachedNetworkImage(
          fadeInDuration: Duration.zero,
          fadeOutDuration: Duration.zero,
          imageUrl: ch.logo!,
          memCacheWidth: 720,
          width: 80,
          height: 80,
          fit: BoxFit.contain,
          errorWidget: (a, b, c) => _in(ch),
        )
      : _in(ch);
  Widget _in(Channel ch) => Text(
    ch.displayName.isNotEmpty ? ch.displayName[0].toUpperCase() : '?',
    style: const TextStyle(
      color: _hourRed,
      fontSize: 40,
      fontWeight: FontWeight.bold,
    ),
  );

  Future<void> _chg(int direction) async {
    final nextIndex = _idx + direction;
    if (nextIndex < 0 || nextIndex >= widget.allChannels.length) return;
    // Guardar el episodio que se deja antes de saltar al siguiente.
    _persistFinalProgress();
    setState(() => _idx = nextIndex);
    await _playChannel(widget.allChannels[nextIndex]);
  }

  void _togglePlayPause() {
    // Ignorar también teclas multimedia/mandos: en vivo no se pausa la señal.
    if (_isLive) return;
    final v = _vc;
    if (v == null || !v.value.isInitialized) return;
    final activeSource = _selectedServerUrl ?? _activeServerUrl;
    if (!v.value.isPlaying && !_isLive && activeSource != null) {
      _armStartupProgressWatchdog(
        ch: _currentChannel,
        sourceUrl: activeSource,
        controller: v,
        generation: _playbackGeneration,
      );
    }
    v.value.isPlaying ? v.pause() : v.play();
    // Pausar es un buen momento para persistir: la posicion mostrada ya no
    // va a cambiar hasta que el usuario retome.
    if (!v.value.isPlaying) _persistFinalProgress();
    setState(() {});
  }

  void _toggleOrientation() {
    setState(() => _landscape = !_landscape);
    if (_landscape) {
      _forcedLandscape = true;
    } else {
      _forcedPortrait = true;
    }
    unawaited(
      SystemChrome.setPreferredOrientations(
        hourTvPlayerOrientations(forceLandscape: _landscape),
      ),
    );
    _showChromeControls();
  }

  void _showChromeControls() {
    if (mounted) setState(() => _chromeVisible = true);
    _chromeTimer?.cancel();
    _chromeTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && !_showList) setState(() => _chromeVisible = false);
    });
  }

  void _toggleChrome() {
    if (_chromeVisible) {
      _chromeTimer?.cancel();
      setState(() => _chromeVisible = false);
    } else {
      _showChromeControls();
    }
  }

  Future<void> _seekBy(Duration amount) async {
    // En vivo no hay a dónde adelantar ni retroceder (doble toque, deslizar).
    if (_isLive) return;
    final vc = _vc;
    if (vc == null || !vc.value.isInitialized) return;
    final durationMs = vc.value.duration.inMilliseconds;
    if (durationMs <= 0) return;
    final targetMs = (vc.value.position.inMilliseconds + amount.inMilliseconds)
        .clamp(0, durationMs);
    await vc.seekTo(Duration(milliseconds: targetMs));
    _showGesture('${amount.isNegative ? '-' : '+'}${amount.inSeconds.abs()} s');
    _showChromeControls();
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (velocity.abs() < 120) return;
    unawaited(_seekBy(Duration(seconds: velocity < 0 ? 10 : -10)));
  }

  // Doble toque estilo Netflix/YouTube: toca dos veces el lado izquierdo del
  // video para retroceder 5s, el derecho para adelantar 5s. Se guarda dónde
  // cayó el primer toque del doble-tap porque `onDoubleTap` no trae posición.
  Offset? _doubleTapPosition;
  void _onDoubleTapDown(TapDownDetails details) {
    _doubleTapPosition = details.localPosition;
  }

  void _onDoubleTapSeek() {
    final position = _doubleTapPosition;
    if (position == null) return;
    final isRightSide = position.dx > MediaQuery.sizeOf(context).width / 2;
    unawaited(_seekBy(Duration(seconds: isRightSide ? 5 : -5)));
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _verticalGestureOnRight =
        details.localPosition.dx > MediaQuery.sizeOf(context).width / 2;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    final change = -(details.primaryDelta ?? 0) / 260;
    if (_verticalGestureOnRight) {
      _volume = (_volume + change).clamp(0.0, 1.0);
      _vc?.setVolume(_volume);
      _showGesture('Volumen ${(_volume * 100).round()}%');
    } else {
      _screenDim = (_screenDim - change).clamp(0.0, 0.72);
      _showGesture('Brillo ${((1 - _screenDim) * 100).round()}%');
    }
  }

  void _showGesture(String label) {
    _gestureTimer?.cancel();
    if (mounted) setState(() => _gestureLabel = label);
    _gestureTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _gestureLabel = null);
    });
  }

  Future<void> _enterPictureInPicture() async {
    final size = _vc?.value.size;
    try {
      final entered =
          await _platform.invokeMethod<bool>('enterPictureInPicture', {
            'width': (size?.width.round() ?? 16).clamp(1, 239),
            'height': (size?.height.round() ?? 9).clamp(1, 239),
          }) ??
          false;
      if (!entered && mounted) {
        await _showMessage(
          'Picture-in-Picture',
          'Este dispositivo no permite Picture-in-Picture.',
        );
      } else if (mounted) {
        setState(() => _chromeVisible = false);
      }
    } on PlatformException catch (error) {
      if (mounted) {
        await _showMessage(
          'Picture-in-Picture',
          error.message ?? 'No se pudo activar Picture-in-Picture.',
        );
      }
    }
  }

  Future<void> _openCastSettings() async {
    final res = await CastService.instance.openCastSettings();
    if (!mounted) return;
    if (!res.opened) {
      await _showMessage(
        'Transmitir',
        res.errorMessage ??
            'Este dispositivo no ofrece ninguna actividad compatible para transmitir o duplicar pantalla.',
      );
      return;
    }
    if (res.target == CastSettingsTarget.display) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Se abrieron los Ajustes de pantalla como último recurso. Si tu televisor no aparece allí, consulta los ajustes de conexión de tu dispositivo.',
          ),
          duration: Duration(seconds: 4),
        ),
      );
    }
  }

  Future<void> _initializeCast() async {
    RemotePlayback.active.addListener(_onCastChanged);
    // El descubrimiento Chromecast arranca ya, para que al abrir el panel la
    // lista este poblada en vez de tener que esperar desde cero.
    if (await CastService.instance.initialize()) {
      await CastService.instance.startDiscovery();
    }
  }

  void _onCastChanged() {
    if (!mounted) return;
    final connected = RemotePlayback.active.value != null;
    final disconnected = _castConnected && !connected;
    if (connected) unawaited(_vc?.pause());
    setState(() => _castConnected = connected);
    if (disconnected) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('La transmisión terminó.'),
          action: SnackBarAction(
            label: 'Reanudar aquí',
            onPressed: () => unawaited(_vc?.play()),
          ),
        ),
      );
    }
  }

  /// Boton de transmitir con la identidad de la app: capsula con borde rojo,
  /// icono y etiqueta. Antes era un IconButton suelto que no se distinguia de
  /// los demas y no decia lo que hacia. Cuando hay sesion activa se pinta en
  /// rojo relleno con el estado "Conectado".
  Widget _castButton() {
    final connected = _castConnected;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Material(
        color: connected ? _hourRed : Colors.white.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => unawaited(_openRealCast()),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: connected ? _hourRed : Colors.white24,
                width: 1.2,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  connected ? Icons.cast_connected_rounded : Icons.cast_rounded,
                  color: Colors.white,
                  size: 18,
                ),
                const SizedBox(width: 7),
                Text(
                  connected ? 'Conectado' : 'Transmitir',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Abre el panel de transmision propio de la app.
  ///
  /// Antes, si el descubrimiento aun no habia encontrado nada, este boton
  /// lanzaba `Settings.ACTION_CAST_SETTINGS`: el panel NATIVO de Android, que
  /// saca al usuario de HourTV. Y mientras se buscaba, no parecia hacer nada.
  /// Ahora siempre abre la hoja propia, que ya muestra el estado "buscando".
  Future<void> _openRealCast() async {
    final channel = _currentChannel;
    final playback = await showCastSheet(
      context,
      title: channel.displayName,
      // Lo mismo que se reproduce aqui (embed ya resuelto), con sus
      // cabeceras: el panel las agrega desde el telefono si hacen falta.
      media: () async {
        final url = _resolvedPlaybackUrl ?? _activeServerUrl ?? channel.url;
        return (url: url, headers: _playHeaders);
      },
      posterUrl: channel.backdrop ?? channel.logo,
      position: () => _vc?.value.position ?? Duration.zero,
      mediaType: channel.type,
      // El subtítulo que se ve aquí (o el primero descargable) va al TV,
      // visible si aquí estaba activado.
      subtitle: () async {
        bool castable(HourTvSubtitleTrack t) =>
            t.url != null &&
            !t.isHlsMediaPlaylist &&
            (t.format == SubtitleFormat.srt || t.format == SubtitleFormat.vtt);
        if (castable(_selectedSubtitle)) return _selectedSubtitle;
        return _availableSubtitles.where(castable).firstOrNull;
      },
      subtitleOn: _selectedSubtitle.id != 'off',
    );
    if (!mounted || playback == null) return;
    // Con la transmision activa el video local no debe seguir sonando.
    await _vc?.pause();
    if (mounted) await _openCastControls(playback);
  }

  Future<void> _openCastControls(RemotePlayback playback) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => CastControlsScreen(
          title: widget.allChannels[_idx].displayName,
          playback: playback,
        ),
      ),
    );
    if (mounted) _screenFocus.requestFocus();
  }

  Future<void> _showMessage(String title, String message) async {
    await showHourTvPlayerDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Aceptar'),
          ),
        ],
      ),
    );
    if (mounted) _screenFocus.requestFocus();
  }

  /// Selecciona la pista de audio segun la preferencia guardada en Perfil >
  /// Idioma y subtitulos, si la fuente ofrece una que coincida. Usa la misma
  /// API real de pistas que el selector manual (getAudioTracks/
  /// selectAudioTrack); si el dispositivo o la fuente no la soportan,
  /// simplemente no hace nada (se queda con la pista por defecto).
  Future<void> _applyPreferredAudioLanguage(
    VideoPlayerController controller,
  ) async {
    final preferred = StorageService.getSetting(
      'preferredAudioLanguage',
      defaultValue: 'auto',
    ).toString();
    if (preferred == 'auto') return;
    try {
      if (!controller.isAudioTrackSupportAvailable()) return;
      final tracks = await controller.getAudioTracks();
      final match = tracks
          .where(
            (track) =>
                (track.language ?? '').toLowerCase().startsWith(preferred),
          )
          .firstOrNull;
      if (match != null && !match.isSelected) {
        await controller.selectAudioTrack(match.id);
      }
    } catch (_) {
      // Sin pista compatible o sin soporte: se mantiene la pista por defecto.
    }
  }

  Future<void> _showAudioSelector() async {
    final vc = _vc;
    if (vc == null || !vc.value.isInitialized) return;
    if (!vc.isAudioTrackSupportAvailable()) {
      await _showMessage(
        'Audio',
        'La selección de audio no está disponible en este dispositivo.',
      );
      return;
    }
    try {
      final tracks = await vc.getAudioTracks();
      if (!mounted) return;
      if (tracks.isEmpty) {
        await _showMessage(
          'Audio',
          'Esta fuente solo ofrece la pista de audio predeterminada.',
        );
        return;
      }
      await showHourTvPlayerDialog<void>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
          title: const Text('Pista de audio'),
          children: [
            for (final track in tracks)
              SimpleDialogOption(
                onPressed: () async {
                  Navigator.pop(dialogContext);
                  await vc.selectAudioTrack(track.id);
                },
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    track.isSelected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                  ),
                  title: Text(
                    track.label?.trim().isNotEmpty == true
                        ? track.label!
                        : (track.language?.toUpperCase() ?? 'Audio'),
                  ),
                  subtitle: track.codec == null
                      ? null
                      : Text(track.codec!.toUpperCase()),
                ),
              ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) await _showMessage('Audio', error.toString());
    }
    if (mounted) _screenFocus.requestFocus();
  }

  /// D.I: Al cambiar pista de subtítulos se conserva:
  /// posición, estado play/pause, velocidad y volumen.
  Future<void> _applySubtitleTrack(HourTvSubtitleTrack track) async {
    final vc = _vc;
    if (vc == null) return;

    // D.J: HLS segmentado no compatible → mensaje claro
    if (track.isHlsMediaPlaylist) {
      if (mounted) {
        await _showMessage(
          'Subtítulos no disponibles',
          'Subtítulo HLS no compatible con el reproductor actual.',
        );
      }
      return;
    }

    if (track.id == 'off') {
      await vc.setClosedCaptionFile(null);
      if (mounted && identical(_vc, vc)) {
        setState(() => _selectedSubtitle = track);
      }
      return;
    }

    try {
      final captionFile = await _subtitleController.loadCaptionFile(track);
      if (!mounted || !identical(_vc, vc)) return;
      if (captionFile != null) {
        await vc.setClosedCaptionFile(Future.value(captionFile));
        final savedDelay = StorageService.getSetting(
          _subtitleTimingKey(track),
          defaultValue: 0,
        );
        SubtitleController.applyCaptionDelay(
          vc,
          Duration(milliseconds: savedDelay is int ? savedDelay : 0),
        );
        // No forzar seekTo ni play innecesarios para evitar que ExoPlayer
        // vacíe el búfer o produzca microcongelamientos.
        if (mounted && identical(_vc, vc)) {
          setState(() => _selectedSubtitle = track);
        }
      } else if (mounted) {
        await _showMessage(
          'Subtítulos no disponibles',
          'No se pudo cargar esta pista. Prueba otra opción.',
        );
      }
    } catch (e) {
      // D.F: sanitizar error, no exponer track.url ni tokens
      debugPrint('[SUBTITLES] error type=${e.runtimeType}');
    }
  }

  Future<void> _showSubtitleSelector() async {
    final vc = _vc;
    if (vc == null || !vc.value.isInitialized) return;

    final allTracks = [
      HourTvSubtitleTrack.off,
      if (_availableSubtitles.isNotEmpty) HourTvSubtitleTrack.auto,
      ..._availableSubtitles,
    ];

    if (_availableSubtitles.isEmpty) {
      await _showMessage(
        'Subtítulos',
        'Esta fuente no ofrece subtítulos seleccionables. Se mantienen desactivados.',
      );
      return;
    }

    await showHourTvPlayerDialog<void>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Subtítulos'),
        children: [
          if (_selectedSubtitle.id != 'off')
            SimpleDialogOption(
              onPressed: () {
                Navigator.pop(dialogContext);
                _showSubtitleTimingDialog();
              },
              child: const ListTile(
                leading: Icon(Icons.sync),
                title: Text('Sincronizar subtítulos'),
                subtitle: Text('Adelantar o retrasar para esta edición'),
              ),
            ),
          for (final track in allTracks)
            SimpleDialogOption(
              onPressed: () async {
                Navigator.pop(dialogContext);
                if (track.isAuto) {
                  await StorageService.saveSetting(
                    'preferredSubtitleMode',
                    'auto',
                  );
                  final preferred = StorageService.getSetting(
                    'preferredSubtitleLanguage',
                    defaultValue: 'es',
                  ).toString();
                  final autoTrack = SubtitleController.resolveAutomaticTrack(
                    tracks: _availableSubtitles,
                    profileLanguage: preferred,
                  );
                  await _applySubtitleTrack(autoTrack);
                } else {
                  await StorageService.saveSetting(
                    'preferredSubtitleMode',
                    track.id == 'off' ? 'off' : 'manual',
                  );
                  if (track.id != 'off') {
                    await StorageService.saveSetting(
                      'preferredSubtitleLanguage',
                      track.languageCode,
                    );
                  }
                  await _applySubtitleTrack(track);
                }
              },
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  _selectedSubtitle.id == track.id
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  color: _selectedSubtitle.id == track.id ? _hourRed : null,
                ),
                title: Text(track.label),
                subtitle: track.isHlsMediaPlaylist
                    ? const Text(
                        'Subtítulo HLS no compatible con el reproductor actual',
                        style: TextStyle(color: _hourError, fontSize: 11),
                      )
                    : (track.hearingImpaired
                          ? const Text(
                              'Descriptivo (CC)',
                              style: TextStyle(color: _hourMuted, fontSize: 11),
                            )
                          : null),
              ),
            ),
        ],
      ),
    );
    if (mounted) _screenFocus.requestFocus();
  }

  String _subtitleTimingKey(HourTvSubtitleTrack track) {
    final channel = _currentChannel;
    final source = Uri.tryParse(_activeServerUrl ?? channel.url) ?? Uri();
    final subtitle = Uri.tryParse(track.url ?? '');
    return 'subtitleDelay:${SubtitleController.computeCacheKey(source.replace(query: '', fragment: ''), '${channel.tvgId ?? channel.name}|${subtitle?.host}/${subtitle?.path}|${track.languageCode}')}';
  }

  Future<void> _showSubtitleTimingDialog() async {
    final vc = _vc;
    if (vc == null || _selectedSubtitle.id == 'off') return;
    final key = _subtitleTimingKey(_selectedSubtitle);
    var delay = -vc.value.captionOffset.inMilliseconds;
    await showHourTvPlayerDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          void change(int next) {
            if (!mounted || !identical(vc, _vc)) return;
            update(() => delay = next.clamp(-300000, 300000));
            // La API busca en position + captionOffset: retrasar usa signo negativo.
            SubtitleController.applyCaptionDelay(
              vc,
              Duration(milliseconds: delay),
            );
            unawaited(StorageService.saveSetting(key, delay));
          }

          return AlertDialog(
            title: const Text('Sincronizar subtítulos'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Retraso: ${(delay / 1000).toStringAsFixed(1)} s'),
                const Text(
                  'Si salen antes de la voz, pulsa Retrasar. Si salen después, Adelantar.',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => change(delay - 500),
                      child: const Text('Adelantar 0.5 s'),
                    ),
                    TextButton(
                      onPressed: () => change(delay + 500),
                      child: const Text('Retrasar 0.5 s'),
                    ),
                    TextButton(
                      onPressed: () => change(0),
                      child: const Text('Restablecer'),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Listo'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showQualitySelector() async {
    final generation = _playbackGeneration;
    final controller = _vc;
    final variants = _hlsVariants;
    final master = _hlsMasterUrl;
    if (variants.length < 2 || master == null) {
      final size = _vc?.value.size;
      final resolution = size == null || size.isEmpty
          ? ''
          : ' (${size.height.round()}p)';
      await _showMessage(
        'Calidad',
        'Esta fuente ofrece una sola calidad$resolution.',
      );
      return;
    }
    // -1 = automática.
    final picked = await showHourTvPlayerDialog<int>(
      context: context,
      builder: (dialogContext) {
        Widget option(int height, String label, String? subtitle) =>
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, height),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(label),
                subtitle: subtitle == null ? null : Text(subtitle),
                trailing: (_qualityHeight ?? -1) == height
                    ? const Icon(Icons.check_rounded, color: _hourRed)
                    : null,
              ),
            );
        return SimpleDialog(
          title: const Text('Calidad'),
          children: [
            option(-1, 'Automática', 'Se ajusta a tu conexión'),
            for (final v in variants) option(v.height, v.label, null),
          ],
        );
      },
    );
    if (!mounted ||
        generation != _playbackGeneration ||
        !identical(controller, _vc) ||
        picked == null ||
        picked == (_qualityHeight ?? -1)) {
      if (mounted) _screenFocus.requestFocus();
      return;
    }
    final variant = picked == -1
        ? null
        : variants.firstWhere((v) => v.height == picked);
    _persistFinalProgress();
    _qualityHeight = variant?.height;
    await _init(
      _currentChannel,
      streamUrl: _activeServerUrl,
      isFallbackAttempt: true,
      direct: (url: variant?.url ?? master, headers: _playHeaders),
    );
    if (mounted) _screenFocus.requestFocus();
  }

  Future<void> _showAspectSelector() async {
    await showHourTvPlayerDialog<void>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Relación de aspecto'),
        children: [
          SimpleDialogOption(
            onPressed: () {
              setState(() => _videoFitMode = _VideoFitMode.automatic);
              Navigator.pop(dialogContext);
            },
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.fit_screen_rounded),
              title: const Text('Autom\u00e1tico'),
              subtitle: const Text('Elige el mejor encuadre para la pantalla'),
              trailing: _videoFitMode == _VideoFitMode.automatic
                  ? const Icon(Icons.check_rounded, color: _hourRed)
                  : null,
            ),
          ),
          SimpleDialogOption(
            onPressed: () {
              setState(() => _videoFitMode = _VideoFitMode.contain);
              Navigator.pop(dialogContext);
            },
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.fit_screen_rounded),
              title: const Text('Ajustar'),
              subtitle: const Text('Muestra la imagen completa'),
              trailing: _videoFitMode == _VideoFitMode.contain
                  ? const Icon(Icons.check_rounded, color: _hourRed)
                  : null,
            ),
          ),
          SimpleDialogOption(
            onPressed: () {
              setState(() => _videoFitMode = _VideoFitMode.cover);
              Navigator.pop(dialogContext);
            },
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.zoom_out_map_rounded),
              title: const Text('Llenar (sin deformar)'),
              subtitle: const Text(
                'Recorta los bordes para ocupar la pantalla',
              ),
              trailing: _videoFitMode == _VideoFitMode.cover
                  ? const Icon(Icons.check_rounded, color: _hourRed)
                  : null,
            ),
          ),
        ],
      ),
    );
    if (mounted) _screenFocus.requestFocus();
  }

  Future<void> _showServerSelector() async {
    final channel = _currentChannel;
    final servers = channel.servers;
    if (servers.length < 2) return;
    final selected = await showHourTvPlayerDialog<ChannelServer>(
      context: context,
      builder: (_) => HourTvServerSelector(
        servers: servers,
        activeUrl: _selectedServerUrl ?? _activeServerUrl,
      ),
    );
    if (!mounted ||
        selected == null ||
        selected.url == (_selectedServerUrl ?? _activeServerUrl)) {
      return;
    }
    _persistFinalProgress();
    if (!(_sourcePlan?.select(selected.url) ?? false)) {
      _sourcePlan = PlaybackSourcePlan.forChannel(
        channel,
        preferredUrl: selected.url,
      );
    }
    await _init(channel, streamUrl: selected.url, isFallbackAttempt: true);
    if (mounted) _screenFocus.requestFocus();
  }

  Future<void> _showPlayerOptions() async {
    if (!DeviceProfile.isTv(context) && !DeviceProfile.isDesktop(context)) {
      final channel = _currentChannel;
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: const BoxConstraints(maxWidth: 560),
        builder: (sheetContext) {
          void open(Future<void> Function() action) {
            Navigator.pop(sheetContext);
            unawaited(action());
          }

          return HourTvPlayerOptionsSheet(
            title: 'Opciones de reproducción',
            subtitle: channel.displayName,
            actions: [
              PlayerSheetAction(
                icon: channel.isFavorite
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_outline_rounded,
                label: channel.isFavorite
                    ? 'En Mi lista'
                    : 'Guardar en Mi lista',
                selected: channel.isFavorite,
                subtitle: channel.isFavorite
                    ? 'Toca para quitar este título'
                    : 'Encuéntralo después en tu biblioteca',
                onTap: () => open(() async {
                  final saved = await StorageService.toggleFavorite(channel);
                  if (!mounted) return;
                  setState(() {});
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        saved
                            ? 'Guardado en Mi lista'
                            : 'Eliminado de Mi lista',
                      ),
                      duration: const Duration(seconds: 1),
                    ),
                  );
                }),
              ),
              if (channel.servers.length > 1)
                PlayerSheetAction(
                  icon: Icons.dns_outlined,
                  label: 'Servidor',
                  onTap: () => open(_showServerSelector),
                ),
              PlayerSheetAction(
                icon: Icons.audiotrack_rounded,
                label: 'Audio',
                onTap: () => open(_showAudioSelector),
              ),
              PlayerSheetAction(
                icon: Icons.subtitles_outlined,
                label: 'Subtítulos',
                onTap: () => open(_showSubtitleSelector),
              ),
              PlayerSheetAction(
                icon: Icons.high_quality_outlined,
                label: 'Calidad',
                onTap: () => open(_showQualitySelector),
              ),
              if (!_isLive)
                PlayerSheetAction(
                  icon: Icons.speed_rounded,
                  label: 'Velocidad',
                  onTap: () => open(_showSpeedSelector),
                ),
              PlayerSheetAction(
                icon: Icons.aspect_ratio_rounded,
                label: 'Ajuste de imagen',
                onTap: () => open(_showAspectSelector),
              ),
              if (CastService.isScreenMirroringSupported(context))
                PlayerSheetAction(
                  icon: Icons.screen_share_outlined,
                  label: 'Duplicar pantalla',
                  subtitle: 'Abre la conexión de pantalla de Android',
                  onTap: () => open(_openCastSettings),
                ),
            ],
          );
        },
      );
      if (mounted) _screenFocus.requestFocus();
      return;
    }
    await showHourTvPlayerDialog<void>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Opciones de reproducción'),
        children: [
          SimpleDialogOption(
            onPressed: () async {
              Navigator.pop(dialogContext);
              final channel = widget.allChannels[_idx];
              final favorite = await StorageService.toggleFavorite(channel);
              if (!mounted) return;
              setState(() {});
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    favorite ? 'Guardado en Mi lista' : 'Eliminado de Mi lista',
                  ),
                  duration: const Duration(seconds: 1),
                ),
              );
            },
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                widget.allChannels[_idx].isFavorite
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_outline_rounded,
              ),
              title: Text(
                widget.allChannels[_idx].isFavorite
                    ? 'Quitar de Mi lista'
                    : 'Guardar en Mi lista',
              ),
            ),
          ),
          if (CastService.isScreenMirroringSupported(context))
            SimpleDialogOption(
              onPressed: () {
                Navigator.pop(dialogContext);
                unawaited(_openCastSettings());
              },
              child: const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.screen_share_rounded),
                title: Text('Duplicar pantalla'),
                subtitle: Text(
                  'Abre los ajustes de Android para transmitir o reflejar la pantalla.',
                ),
              ),
            ),
          if (_currentChannel.servers.length > 1)
            SimpleDialogOption(
              onPressed: () {
                Navigator.pop(dialogContext);
                unawaited(_showServerSelector());
              },
              child: const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.dns_rounded),
                title: Text('Servidor'),
              ),
            ),
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_showAudioSelector());
            },
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.audiotrack_rounded),
              title: Text('Audio'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_showSubtitleSelector());
            },
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.subtitles_rounded),
              title: Text('Subtítulos'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_showQualitySelector());
            },
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.high_quality_rounded),
              title: Text('Calidad'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(dialogContext);
              unawaited(_showAspectSelector());
            },
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.aspect_ratio_rounded),
              title: Text('Relación de aspecto'),
            ),
          ),
        ],
      ),
    );
    if (mounted) _screenFocus.requestFocus();
  }

  Future<void> _showSpeedSelector() async {
    final controller = _vc;
    if (controller == null || !controller.value.isInitialized || _isLive) {
      return;
    }
    final selected = await showHourTvPlayerDialog<double>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text(
          'Velocidad de reproducción',
          style: TextStyle(fontFamily: 'Roboto'),
        ),
        children: [
          for (final speed in [.5, .75, 1.0, 1.25, 1.5, 1.75, 2.0])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, speed),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _speedLabel(speed),
                  style: const TextStyle(fontFamily: 'Roboto'),
                ),
                trailing: controller.value.playbackSpeed == speed
                    ? const Icon(Icons.check_rounded, color: _hourRed)
                    : null,
              ),
            ),
        ],
      ),
    );
    if (!mounted || !identical(controller, _vc) || selected == null) return;
    await controller.setPlaybackSpeed(selected);
    if (mounted && identical(controller, _vc)) _showChromeControls();
  }

  static String _speedLabel(double speed) =>
      '${speed == speed.roundToDouble() ? speed.toInt() : speed}×';

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final desktop = DeviceProfile.isDesktop(context);

    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.backspace) {
      if (_showList) {
        setState(() => _showList = false);
      } else if (_cc?.isFullScreen == true) {
        _cc?.exitFullScreen();
      } else if (!desktop && _chromeVisible) {
        _chromeTimer?.cancel();
        setState(() => _chromeVisible = false);
      } else {
        Navigator.maybePop(context);
      }
      return KeyEventResult.handled;
    }

    if (_showList) return KeyEventResult.ignored;

    final playKey =
        key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause ||
        key == LogicalKeyboardKey.space ||
        (desktop && key == LogicalKeyboardKey.keyK) ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    if (playKey) {
      _togglePlayPause();
      _showChromeControls();
      return KeyEventResult.handled;
    }

    if (desktop && key == LogicalKeyboardKey.keyM) {
      _volume = _volume > 0 ? 0 : 1;
      _vc?.setVolume(_volume);
      _showGesture(_volume == 0 ? 'Silencio' : 'Volumen 100%');
      _showChromeControls();
      return KeyEventResult.handled;
    }
    if (desktop && key == LogicalKeyboardKey.keyF) {
      final controller = _cc;
      if (controller != null) {
        controller.isFullScreen
            ? controller.exitFullScreen()
            : controller.enterFullScreen();
      }
      _showChromeControls();
      return KeyEventResult.handled;
    }
    if (desktop && key == LogicalKeyboardKey.arrowUp) {
      _volume = (_volume + .1).clamp(0.0, 1.0);
      _vc?.setVolume(_volume);
      _showGesture('Volumen ${(_volume * 100).round()}%');
      return KeyEventResult.handled;
    }
    if (desktop && key == LogicalKeyboardKey.arrowDown) {
      _volume = (_volume - .1).clamp(0.0, 1.0);
      _vc?.setVolume(_volume);
      _showGesture('Volumen ${(_volume * 100).round()}%');
      return KeyEventResult.handled;
    }

    if (_isLive &&
        (key == LogicalKeyboardKey.channelDown ||
            key == LogicalKeyboardKey.mediaTrackPrevious)) {
      unawaited(_chg(-1));
      _showChromeControls();
      return KeyEventResult.handled;
    }
    if (_isLive &&
        (key == LogicalKeyboardKey.channelUp ||
            key == LogicalKeyboardKey.mediaTrackNext)) {
      unawaited(_chg(1));
      _showChromeControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.mediaRewind) {
      unawaited(_seekBy(const Duration(seconds: -10)));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.mediaFastForward) {
      unawaited(_seekBy(const Duration(seconds: 10)));
      return KeyEventResult.handled;
    }
    if (!desktop && key == LogicalKeyboardKey.arrowUp) {
      _showChromeControls();
      unawaited(_showPlayerOptions());
      return KeyEventResult.handled;
    }
    if (!desktop && _isLive && key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _showList = true;
        _chromeVisible = true;
      });
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_showList && !_chromeVisible,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) return;
      if (_showList) {
        setState(() => _showList = false);
      } else if (_chromeVisible) {
        setState(() => _chromeVisible = false);
      }
    },
    child: Focus(
      focusNode: _screenFocus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleChrome,
          onDoubleTapDown: _onDoubleTapDown,
          onDoubleTap: _onDoubleTapSeek,
          onHorizontalDragEnd: _onHorizontalDragEnd,
          onVerticalDragStart: _onVerticalDragStart,
          onVerticalDragUpdate: _onVerticalDragUpdate,
          child: Stack(
            children: [
              // El video va FUERA del SafeArea, a sangre: dentro, el
              // inset del recorte de camara le dejaba franjas negras a
              // los lados en horizontal. Los controles si respetan el
              // SafeArea, para no quedar debajo del notch.
              //
              // OJO: en Android el video va dentro de un `Center` con
              // restricciones SUELTAS. Se intento unificarlo con el
              // resto de plataformas usando Positioned.fill +
              // SizedBox.expand (restricciones ajustadas) y la pantalla
              // volvio a quedarse en negro con el audio sonando: el
              // decodificador seguia entregando fotogramas (logcat:
              // queueBuffer fps=30) pero la textura externa no se
              // componia. Verificado en el Infinix. No cambiar sin
              // probar en dispositivo.
              if (defaultTargetPlatform == TargetPlatform.android)
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Center(
                      child: _loading
                          ? _androidLoadingSurface()
                          : _err != null
                          ? _ew()
                          : _cc != null
                          ? _androidVideoStage()
                          : const SizedBox(),
                    ),
                  ),
                )
              else
                Positioned.fill(
                  child: RepaintBoundary(
                    child: _loading
                        ? Center(child: _lw())
                        : _err != null
                        ? Center(child: _ew())
                        : _vc != null
                        ? _videoStage()
                        : const SizedBox(),
                  ),
                ),
              if (!DeviceProfile.isTv(context) &&
                  !DeviceProfile.isDesktop(context))
                Positioned.fill(
                  child: HourTvPlayerScrim(visible: _chromeVisible),
                ),
              // Positioned.fill obligatorio: como hijo sin posicionar,
              // este SafeArea se dimensionaba a su contenido, y el Stack
              // de dentro solo tiene hijos Positioned, asi que colapsaba
              // a 0x0 y arrastraba al Stack exterior. Resultado: pantalla
              // completamente negra, sin video y sin controles.
              Positioned.fill(
                child: RepaintBoundary(
                  child: SafeArea(
                    minimum: EdgeInsets.symmetric(
                      horizontal: DeviceProfile.isTv(context) ? 12 : 0,
                    ),
                    child: Stack(
                      children: [
                        if (_screenDim > 0)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: ColoredBox(
                                color: Colors.black.withValues(
                                  alpha: _screenDim,
                                ),
                              ),
                            ),
                          ),
                        if (_vc != null) _subtitleOverlay(_vc!),
                        // One fullscreen handoff surface owns the artwork,
                        // source wheel and the single fade after playback is
                        // really advancing. Never cross-fade duplicate layers.
                        if (_useServerHandoff &&
                            _handoffStarted &&
                            _err == null)
                          Positioned.fill(
                            child: ValueListenableBuilder<bool>(
                              valueListenable: _handoffReady,
                              builder: (_, ready, _) => _serverHandoff(ready),
                            ),
                          ),
                        Positioned.fill(child: _playbackCenter()),
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: PlayerChromeVisibility(
                            visible: _chromeVisible,
                            child: _tb(),
                          ),
                        ),
                        if (_chromeVisible &&
                            DeviceProfile.isTv(context) &&
                            !_showList)
                          Positioned(
                            left: 46,
                            right: 46,
                            bottom: 34,
                            child: _tvTransport(),
                          ),
                        if (!DeviceProfile.isDesktop(context) &&
                            !DeviceProfile.isTv(context) &&
                            !_showList) ...[
                          Positioned(
                            left: 16,
                            right: 16,
                            bottom: 8,
                            child: PlayerChromeVisibility(
                              visible: _chromeVisible,
                              child: _touchTransport(),
                            ),
                          ),
                        ],
                        if (_chromeVisible &&
                            DeviceProfile.isDesktop(context) &&
                            !_showList)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: Center(child: _desktopShortcutHint()),
                            ),
                          ),
                        if (_gestureLabel != null)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: Center(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black87,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    _gestureLabel!,
                                    style: const TextStyle(color: Colors.white),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (_vc != null) _introPrompt(),
                        _nextEpisodePrompt(),
                        _endOfPlaybackOverlay(),
                        if (_showList && _isLive) _ov(),
                        if (_chromeVisible &&
                            !_showList &&
                            _isLive &&
                            !DeviceProfile.isDesktop(context) &&
                            !DeviceProfile.isTv(context)) ...[
                          Positioned(
                            left: 8,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: _nb(
                                Icons.chevron_left,
                                () => _chg(-1),
                                label: 'Canal anterior',
                              ),
                            ),
                          ),
                          Positioned(
                            right: 8,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: _nb(
                                Icons.chevron_right,
                                () => _chg(1),
                                label: 'Canal siguiente',
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  /// Linea de subtitulo con el tamaño/negrita elegidos en Perfil. Usa
  /// ValueListenableBuilder para repintar SOLO esta capa cuando cambia el
  /// caption, sin reconstruir el arbol completo en cada frame (clave para el
  /// TV Box). Aparece unicamente cuando la fuente entrega subtitulos.
  Widget _subtitleOverlay(VideoPlayerController controller) {
    return Positioned(
      left: 24,
      right: 24,
      // Keep captions near the lower edge during playback, lifting them only
      // while transport controls are visible so neither layer obscures the other.
      bottom:
          MediaQuery.paddingOf(context).bottom +
          (_chromeVisible
              ? (DeviceProfile.isTv(context) ? 120.0 : 88.0)
              : (DeviceProfile.isTv(context) ? 32.0 : 20.0)),
      child: IgnorePointer(
        child: _VideoSelector(
          controller: controller,
          select: (v) => v.caption.text,
          builder: (context, value) {
            final text = value.caption.text.trim();
            if (text.isEmpty) return const SizedBox.shrink();
            return Center(child: _subtitleStyle.build(text));
          },
        ),
      ),
    );
  }

  /// Conserva en Android el arbol de Chewie, estable con Skia. Ajustar y
  /// automatico respetan la relacion original; Llenar usa el Transform.scale
  /// que ya era fiable antes de introducir el render con FittedBox.
  /// Escena de video en Android. Recupera el encogido de creditos --que se
  /// perdio al pasar el render a Chewie-- sin volver a imponer restricciones
  /// ajustadas: se limita el maximo con un ConstrainedBox, asi el hijo sigue
  /// recibiendo restricciones SUELTAS y la textura se sigue componiendo.
  Widget _androidVideoStage() {
    final chewie = _cc;
    if (chewie == null) return const SizedBox();
    return ValueListenableBuilder<bool>(
      valueListenable: _creditsMode,
      builder: (context, credits, _) {
        final surface = _androidChewieSurface(chewie);
        if (!credits) return surface;
        final size = MediaQuery.sizeOf(context);
        return AnimatedSize(
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: size.width * .68,
              maxHeight: size.height * .68,
            ),
            child: surface,
          ),
        );
      },
    );
  }

  Widget _androidChewieSurface(ChewieController chewie) {
    final controller = _vc;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.shrink();
    }
    final videoAr = controller.value.aspectRatio > 0
        ? controller.value.aspectRatio
        : 16 / 9;
    // Se dibuja VideoPlayer directo, en una caja con la proporción actual del
    // video y restricciones sueltas desde arriba. Chewie congelaba la
    // proporción del arranque y metía una caja extra con la proporción de la
    // pantalla: "Llenar" no llenaba y, al cambiar de calidad, estiraba.
    //
    // Se mide la caja real que ocupa el video, no la pantalla entera: en modo
    // creditos `_androidVideoStage` reduce esa caja.
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
          return AspectRatio(
            aspectRatio: videoAr,
            child: VideoPlayer(controller),
          );
        }
        final boxAr = width / height;
        final cover = switch (_videoFitMode) {
          _VideoFitMode.contain => false,
          _VideoFitMode.cover => true,
          _VideoFitMode.automatic => _shouldFill(videoAr, boxAr),
        };
        // Siempre el mismo árbol (ClipRect > OverflowBox > SizedBox >
        // VideoPlayer) y solo cambia el tamaño: si cambiara la estructura al
        // pasar de Llenar a Ajustar, la vista nativa del video se recrea y la
        // pantalla queda en negro.
        //
        // OJO: aqui NO se puede usar Transform.scale. Impeller esta
        // desactivado (Skia) y video_player pinta una textura externa: con una
        // matriz de escala la superficie no se compone y queda en negro. Se
        // agranda la CAJA por layout, con la proporcion exacta del video (sin
        // deformar), y se recorta lo que sobra.
        final wider = videoAr > boxAr;
        final target = (cover ? wider : !wider)
            ? Size(height * videoAr, height)
            : Size(width, width / videoAr);
        return ClipRect(
          child: OverflowBox(
            maxWidth: target.width,
            maxHeight: target.height,
            child: SizedBox(
              width: target.width,
              height: target.height,
              child: VideoPlayer(controller),
            ),
          ),
        );
      },
    );
  }

  Widget _videoStage() {
    return ValueListenableBuilder<bool>(
      valueListenable: _creditsMode,
      builder: (context, credits, _) {
        return LayoutBuilder(
          // OJO: nada de `alignment` aqui. Con alignment el Container pasa
          // restricciones SUELTAS al hijo, y un FittedBox con restricciones
          // sueltas no escala: se queda con el tamaño nativo del video
          // (1920x1080) y se sale de la pantalla -> se oia el audio pero la
          // imagen no aparecia. Solo con padding el hijo recibe
          // restricciones ajustadas y el modo creditos igual encoge.
          builder: (context, constraints) => AnimatedContainer(
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutCubic,
            padding: credits
                ? EdgeInsets.fromLTRB(
                    24,
                    28,
                    constraints.maxWidth * .28,
                    constraints.maxHeight * .28,
                  )
                : EdgeInsets.zero,
            decoration: credits
                ? BoxDecoration(
                    border: Border.all(color: Colors.white24, width: 2),
                  )
                : null,
            child: SizedBox.expand(child: _videoSurface()),
          ),
        );
      },
    );
  }

  Widget _videoSurface() {
    final controller = _vc;
    if (controller == null || !controller.value.isInitialized) {
      return const ColoredBox(color: Colors.black);
    }
    if (DeviceProfile.isDesktop(context)) {
      final chewie = _cc;
      return chewie == null
          ? const ColoredBox(color: Colors.black)
          : Chewie(controller: chewie);
    }

    // Android no pasa por aqui: usa `_androidVideoStage`, con su propio
    // arbol de Chewie (ver el comentario en build).
    final videoSize = controller.value.size;
    final videoAr = controller.value.aspectRatio > 0
        ? controller.value.aspectRatio
        : 16 / 9;
    return LayoutBuilder(
      builder: (context, constraints) {
        final screenAr = constraints.maxWidth / constraints.maxHeight;
        final fit = switch (_videoFitMode) {
          _VideoFitMode.contain => BoxFit.contain,
          _VideoFitMode.cover => BoxFit.cover,
          _VideoFitMode.automatic =>
            _shouldFill(videoAr, screenAr) ? BoxFit.cover : BoxFit.contain,
        };
        final width = videoSize.width > 0 ? videoSize.width : 16.0;
        final height = videoSize.height > 0 ? videoSize.height : 9.0;
        return ColoredBox(
          color: Colors.black,
          child: Center(
            child: FittedBox(
              fit: fit,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: width,
                height: height,
                child: VideoPlayer(controller),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Decide si en modo automatico se llena la pantalla (recortando) o se
  /// conserva la imagen completa (con franjas).
  ///
  /// Se mide la fraccion de imagen que se perderia al llenar, no una
  /// "diferencia relativa" abstracta. El umbral anterior era .18, y un 16:9 en
  /// un telefono de 2436x1080 da .21: se pasaba por poquisimo, asi que
  /// automatico NUNCA llenaba y siempre salian las franjas laterales.
  ///
  /// Llenar un 2.25:1 con un 16:9 cuesta un 21% de alto, recortado a partes
  /// iguales arriba y abajo. Se acepta hasta un 25%: a cambio desaparecen las
  /// franjas. Por encima de eso (contenido 4:3 o vertical) se conserva la
  /// imagen entera, porque recortar medio cuadro es peor que la franja. Quien
  /// quiera el fotograma completo tiene "Ajustar" en las opciones.
  static bool _shouldFill(double videoAr, double screenAr) {
    if (!videoAr.isFinite || !screenAr.isFinite) return false;
    if (videoAr <= 0 || screenAr <= 0) return false;
    final smaller = videoAr < screenAr ? videoAr : screenAr;
    final larger = videoAr < screenAr ? screenAr : videoAr;
    return 1 - (smaller / larger) <= .25;
  }

  /// One central status, independent of the chrome's tap/auto-hide policy.
  /// TV, desktop and live streams only use its buffering indicator; their
  /// existing transport controls remain unchanged (live has no pause/seek).
  Widget _playbackCenter() {
    final controller = _vc;
    if (controller == null || _loading || _err != null) {
      return const SizedBox.shrink();
    }
    final touchControlsVisible =
        _chromeVisible &&
        !_showList &&
        !_isLive &&
        !DeviceProfile.isTv(context) &&
        !DeviceProfile.isDesktop(context);
    return _VideoSelector(
      controller: controller,
      // Position/buffer-range ticks must not rebuild the central controls.
      select: (v) => (v.isPlaying, v.isBuffering, v.isInitialized, v.hasError),
      builder: (context, value) {
        if (!value.isInitialized || value.hasError) {
          return const SizedBox.shrink();
        }
        return HourTvPlaybackCenter(
          controlsVisible: touchControlsVisible,
          isBuffering:
              value.isBuffering && (!_useServerHandoff || _handoffReady.value),
          isPlaying: value.isPlaying,
          onTogglePlayback: () {
            _togglePlayPause();
            _showChromeControls();
          },
          onSeekBackward: () =>
              unawaited(_seekBy(const Duration(seconds: -10))),
          onSeekForward: () => unawaited(_seekBy(const Duration(seconds: 10))),
        );
      },
    );
  }

  Widget _handoffArtwork() {
    final image = _currentChannel.backdrop ?? _currentChannel.logo;
    if (image == null || image.isEmpty) return const SizedBox.expand();
    return SizedBox.expand(
      child: CachedNetworkImage(
        imageUrl: image,
        fit: BoxFit.cover,
        memCacheWidth: 1280,
        fadeInDuration: Duration.zero,
        fadeOutDuration: Duration.zero,
        errorWidget: (_, _, _) => const SizedBox.shrink(),
      ),
    );
  }

  Widget _androidLoadingSurface() {
    final controller = _vc;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_activePlaybackEngine == PlaybackEngineBackend.mpv &&
            controller != null)
          IgnorePointer(child: RepaintBoundary(child: VideoPlayer(controller))),
        Center(child: _useServerHandoff ? _handoffArtwork() : _lw()),
      ],
    );
  }

  Widget _serverHandoff(bool ready) {
    final servers = _currentChannel.servers;
    final plan = _sourcePlan;
    final urls = plan?.sources ?? servers.map((server) => server.url).toList();
    final names = <String>[];
    for (var index = 0; index < urls.length; index++) {
      String? label;
      for (final server in servers) {
        if (server.url == urls[index] && server.name.trim().isNotEmpty) {
          label = server.name.trim();
          break;
        }
      }
      names.add(
        label ?? (index == 0 ? 'Fuente principal' : 'Alternativa $index'),
      );
    }
    if (names.isEmpty) names.add('Servidor');
    final selected =
        plan?.currentIndex ??
        servers.indexWhere(
          (server) => server.url == (_selectedServerUrl ?? _activeServerUrl),
        );
    return HourTvServerHandoff(
      names: names,
      activeIndex: selected < 0 ? 0 : selected,
      ready: ready,
      artwork: _handoffArtwork(),
    );
  }

  /// Barra inferior: línea de tiempo gruesa y fácil de arrastrar, tiempos y
  /// el botón para girar a horizontal (el reproductor abre en vertical).
  Widget _touchTransport() {
    final controller = _vc;
    if (controller == null) return const SizedBox.shrink();
    final rotate = IconButton(
      tooltip: _landscape ? 'Vertical' : 'Horizontal',
      onPressed: _toggleOrientation,
      icon: Icon(
        _landscape ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
        color: Colors.white,
        size: 28,
      ),
    );
    // La barra muestra segundos: redibujar una vez por segundo basta.
    return _VideoSelector(
      controller: controller,
      select: (v) => (
        v.isInitialized,
        v.duration,
        v.position.inSeconds,
        v.buffered.isEmpty ? 0 : v.buffered.last.end.inSeconds,
        v.playbackSpeed,
      ),
      builder: (context, value) {
        final durationMs = value.duration.inMilliseconds.toDouble();
        if (value.isInitialized && durationMs > 0 && !_isLive) {
          return ValueListenableBuilder<double?>(
            valueListenable: _scrubMs,
            builder: (context, scrub, _) =>
                _timeline(controller, value, durationMs, scrub),
          );
        }
        return Row(
          children: [
            if (_isLive)
              DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xFFE53935),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  child: Text(
                    'EN VIVO',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: .8,
                    ),
                  ),
                ),
              )
            else
              const Expanded(
                child: LinearProgressIndicator(
                  minHeight: 3,
                  color: _hourRed,
                  backgroundColor: Colors.white24,
                ),
              ),
            if (_isLive) const Spacer(),
            rotate,
          ],
        );
      },
    );
  }

  /// Una sola fila como Netflix: tiempo, barra, restante y girar.
  Widget _timeline(
    VideoPlayerController controller,
    VideoPlayerValue value,
    double durationMs,
    double? scrub,
  ) {
    final buffered = value.buffered.isEmpty
        ? 0.0
        : value.buffered.last.end.inMilliseconds.toDouble();
    final shown = (scrub ?? value.position.inMilliseconds.toDouble()).clamp(
      0.0,
      durationMs,
    );
    const timeStyle = TextStyle(
      fontFamily: 'Roboto',
      color: Colors.white,
      fontSize: 12.5,
      fontWeight: FontWeight.w600,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            activeTrackColor: _hourRed,
            inactiveTrackColor: Colors.white24,
            secondaryActiveTrackColor: Colors.white54,
            thumbColor: _hourRed,
            overlayColor: _hourRed.withValues(alpha: .2),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
          ),
          child: Slider(
            value: shown,
            max: durationMs,
            secondaryTrackValue: buffered.clamp(0.0, durationMs),
            onChangeStart: (_) => _chromeTimer?.cancel(),
            onChanged: (v) => _scrubMs.value = v,
            onChangeEnd: (v) async {
              await controller.seekTo(Duration(milliseconds: v.round()));
              _scrubMs.value = null;
              _showChromeControls();
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Text(
                _formatPlaybackTime(Duration(milliseconds: shown.round())),
                style: timeStyle,
              ),
              const Spacer(),
              Text(
                '-${_formatPlaybackTime(value.duration - Duration(milliseconds: shown.round()))}',
                style: timeStyle.copyWith(
                  color: Colors.white70,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        HourTvMobilePlayerToolbar(
          qualityLabel: _qualityHeight == null ? 'Auto' : '${_qualityHeight}p',
          speedLabel: _speedLabel(value.playbackSpeed),
          landscape: _landscape,
          onAudio: () => unawaited(_showAudioSelector()),
          onSubtitles: () => unawaited(_showSubtitleSelector()),
          subtitlesEnabled: _selectedSubtitle.id != 'off',
          onQuality: () => unawaited(_showQualitySelector()),
          onSpeed: () => unawaited(_showSpeedSelector()),
          onPip: () => unawaited(_enterPictureInPicture()),
          onSettings: () => unawaited(_showPlayerOptions()),
          onFullscreen: _toggleOrientation,
        ),
      ],
    );
  }

  Widget _introPrompt() {
    final controller = _vc;
    if (controller == null || !_isSeriesEpisode) {
      return const SizedBox.shrink();
    }
    final op = _skipIntervals.where((i) => i.type == 'op').toList();
    if (op.isNotEmpty) {
      // AniSkip data: show button during the actual opening interval.
      final interval = op.first;
      return Positioned(
        right: 24,
        bottom: DeviceProfile.isTv(context) ? 160 : 120,
        child: _VideoSelector(
          controller: controller,
          select: (v) => (v.isInitialized, v.position.inSeconds),
          builder: (context, value) {
            final pos = value.position.inSeconds.toDouble();
            if (!value.isInitialized ||
                pos < interval.startTime - 2 ||
                pos > interval.endTime - 3 ||
                _playbackEnded.value) {
              return const SizedBox.shrink();
            }
            return _overlayAction(
              icon: Icons.skip_next_rounded,
              label: 'Omitir intro',
              onTap: () => unawaited(_skipToEnd(interval)),
            );
          },
        ),
      );
    }
    // Fallback: estimated fixed skip for first 70 seconds.
    return Positioned(
      right: 24,
      bottom: DeviceProfile.isTv(context) ? 160 : 120,
      child: _VideoSelector(
        controller: controller,
        select: (v) =>
            v.isInitialized &&
            v.position.inSeconds >= 5 &&
            v.position.inSeconds <= 70,
        builder: (context, value) {
          final seconds = value.position.inSeconds;
          if (!value.isInitialized ||
              seconds < 5 ||
              seconds > 70 ||
              _playbackEnded.value) {
            return const SizedBox.shrink();
          }
          return _overlayAction(
            icon: Icons.skip_next_rounded,
            label: 'Omitir intro \u00b7 estimado',
            onTap: () => unawaited(_skipEstimatedIntro()),
          );
        },
      ),
    );
  }

  Widget _nextEpisodePrompt() {
    if (!_hasNextEpisode) return const SizedBox.shrink();
    final next = widget.allChannels[_idx + 1];
    return Positioned(
      right: 24,
      bottom: 24,
      child: ValueListenableBuilder<int?>(
        valueListenable: _nextEpisodeCountdown,
        builder: (context, seconds, _) {
          if (seconds == null) return const SizedBox.shrink();
          final artwork = next.backdrop ?? next.logo;
          return Container(
            width: DeviceProfile.isTv(context) ? 390 : 340,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xF2111113),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white24),
              boxShadow: const [
                BoxShadow(
                  color: Color(0xCC000000),
                  blurRadius: 28,
                  offset: Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'SIGUIENTE EPISODIO',
                  style: TextStyle(
                    color: _hourRed,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.1,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 112,
                        height: 64,
                        child: artwork == null
                            ? const ColoredBox(
                                color: _hourSurface,
                                child: Icon(
                                  Icons.movie_rounded,
                                  color: Colors.white54,
                                ),
                              )
                            : CachedNetworkImage(
                                fadeInDuration: Duration.zero,
                                fadeOutDuration: Duration.zero,
                                imageUrl: artwork,
                                memCacheWidth: 320,
                                fit: BoxFit.cover,
                                errorWidget: (_, _, _) =>
                                    const ColoredBox(color: _hourSurface),
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            next.displayName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            'Reproducci\u00f3n autom\u00e1tica en $seconds s',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _overlayAction(
                        icon: Icons.play_arrow_rounded,
                        label: 'Reproducir ahora',
                        primary: true,
                        onTap: () => unawaited(_playNextEpisode()),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _overlayAction(
                        icon: Icons.close_rounded,
                        label: 'Cancelar',
                        onTap: _cancelAutoNext,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _endOfPlaybackOverlay() {
    return Positioned.fill(
      child: ValueListenableBuilder<bool>(
        valueListenable: _playbackEnded,
        builder: (context, ended, _) {
          if (!ended || _isLive) return const SizedBox.shrink();
          return ColoredBox(
            color: const Color(0xF20B0B0B),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.check_circle_outline_rounded,
                        color: _hourRed,
                        size: 52,
                      ),
                      const SizedBox(height: 18),
                      Text(
                        _currentChannel.displayName,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: DeviceProfile.isTv(context) ? 32 : 24,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Has llegado al final.',
                        style: TextStyle(color: Colors.white70),
                      ),
                      const SizedBox(height: 26),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          if (_hasNextEpisode)
                            _overlayAction(
                              icon: Icons.skip_next_rounded,
                              label: 'Siguiente episodio',
                              primary: true,
                              autofocus: true,
                              onTap: () => unawaited(_playNextEpisode()),
                            ),
                          _overlayAction(
                            icon: Icons.replay_rounded,
                            label: 'Reproducir de nuevo',
                            primary: !_hasNextEpisode,
                            autofocus: !_hasNextEpisode,
                            onTap: () => unawaited(_replayCurrent()),
                          ),
                          _overlayAction(
                            icon: Icons.info_outline_rounded,
                            label: 'Ficha y contenido relacionado',
                            onTap: () => Navigator.of(context).maybePop(),
                          ),
                          _overlayAction(
                            icon: Icons.home_rounded,
                            label: 'Volver al inicio',
                            onTap: () => Navigator.of(
                              context,
                            ).popUntil((route) => route.isFirst),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _overlayAction({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool primary = false,
    bool autofocus = false,
  }) {
    final content = Container(
      constraints: const BoxConstraints(minHeight: 46),
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
      decoration: BoxDecoration(
        color: primary ? _hourRed : const Color(0xFF1B1B1E),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: primary ? _hourRed : Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: Colors.white, size: 21),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
    if (DeviceProfile.isTv(context)) {
      return TvFocusable(
        onTap: onTap,
        autofocus: autofocus,
        borderRadius: BorderRadius.circular(11),
        child: content,
      );
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: content,
      ),
    );
  }

  Widget _desktopShortcutHint() {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white12),
      ),
      child: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'MÉTODOS ABREVIADOS',
            style: TextStyle(
              color: _hourRed,
              fontSize: 10,
              fontWeight: FontWeight.w900,
              letterSpacing: 1.1,
            ),
          ),
          SizedBox(height: 10),
          Text(
            'Espacio / K  ·  Play o pausa\n'
            '← / →  ·  Retroceder o avanzar 10 s\n'
            '↑ / ↓  ·  Volumen     M  ·  Silencio     F  ·  Pantalla completa',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white70, fontSize: 11, height: 1.7),
          ),
        ],
      ),
    );
  }

  Widget _lw() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const RepaintBoundary(child: CircularProgressIndicator(color: _hourRed)),
      const SizedBox(height: 16),
      const Text('Cargando...', style: TextStyle(color: Colors.white70)),
    ],
  );
  Widget _ew() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(Icons.error, color: _hourError, size: 48),
      const SizedBox(height: 16),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Text(
          _err ?? '',
          style: const TextStyle(color: Colors.white70),
          textAlign: TextAlign.center,
        ),
      ),
      const SizedBox(height: 24),
      ElevatedButton.icon(
        onPressed: () => _init(
          _currentChannel,
          streamUrl: _selectedServerUrl ?? _activeServerUrl,
        ),
        icon: const Icon(Icons.refresh),
        label: const Text('Reintentar'),
      ),
    ],
  );
  Widget _nb(IconData ic, VoidCallback on, {required String label}) =>
      Semantics(
        button: true,
        label: label,
        child: TvFocusable(
          onTap: on,
          borderRadius: BorderRadius.circular(22),
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Colors.black54,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Icon(ic, color: Colors.white, size: 28),
          ),
        ),
      );

  Widget _tvTransport() {
    final controller = _vc;
    final value = controller?.value;
    final initialized = value?.isInitialized == true;
    final position = value?.position ?? Duration.zero;
    final duration = value?.duration ?? Duration.zero;

    String format(Duration time) {
      String two(int number) => number.toString().padLeft(2, '0');
      final hours = time.inHours;
      final base =
          '${two(time.inMinutes.remainder(60))}:${two(time.inSeconds.remainder(60))}';
      return hours > 0 ? '${two(hours)}:$base' : base;
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 30,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 18, 24, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const _HourPlayerBadge(),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    widget.allChannels[_idx].displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                const Text(
                  'CONTROL REMOTO ACTIVO',
                  style: TextStyle(
                    color: _hourMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                if (!_isLive) ...[
                  _tvControl(
                    icon: Icons.replay_10_rounded,
                    label: 'Atrás',
                    onTap: () =>
                        unawaited(_seekBy(const Duration(seconds: -10))),
                  ),
                  const SizedBox(width: 12),
                ],
                if (!_isLive)
                  _tvControl(
                    icon: value?.isPlaying == true
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    label: value?.isPlaying == true ? 'Pausa' : 'Reproducir',
                    primary: true,
                    onTap: _togglePlayPause,
                  ),
                if (!_isLive) ...[
                  const SizedBox(width: 12),
                  _tvControl(
                    icon: Icons.forward_10_rounded,
                    label: 'Adelante',
                    onTap: () =>
                        unawaited(_seekBy(const Duration(seconds: 10))),
                  ),
                ],
                const SizedBox(width: 12),
                _tvControl(
                  icon: _volume == 0
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  label: 'Volumen',
                  onTap: () {
                    _volume = _volume > 0 ? 0 : 1;
                    _vc?.setVolume(_volume);
                    setState(() {});
                  },
                ),
                // En vivo no hay línea de tiempo: nada que recorrer.
                if (!_isLive) ...[
                  const SizedBox(width: 20),
                  Text(
                    format(position),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: initialized
                          ? VideoProgressIndicator(
                              controller!,
                              allowScrubbing: true,
                              padding: EdgeInsets.zero,
                              colors: const VideoProgressColors(
                                playedColor: _hourRed,
                                bufferedColor: Color(0x99FFFFFF),
                                backgroundColor: Color(0x44FFFFFF),
                              ),
                            )
                          : const LinearProgressIndicator(
                              minHeight: 6,
                              color: _hourRed,
                              backgroundColor: Color(0x44FFFFFF),
                            ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    format(duration),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _tvControl({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool primary = false,
  }) {
    return TvFocusable(
      onTap: onTap,
      autofocus: primary,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        width: primary ? 76 : 64,
        height: primary ? 64 : 56,
        decoration: BoxDecoration(
          color: primary ? _hourRed : const Color(0xFF1A1A1D),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: Colors.white, size: primary ? 31 : 25),
            const SizedBox(height: 2),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 8,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tb() {
    final ch = _currentChannel;
    if (!_isLive &&
        !DeviceProfile.isTv(context) &&
        !DeviceProfile.isDesktop(context)) {
      final index = ch.servers.indexWhere(
        (server) => server.url == (_selectedServerUrl ?? _activeServerUrl),
      );
      final server = ch.servers.isEmpty
          ? null
          : ch.servers[index < 0 ? 0 : index];
      final host = Uri.tryParse(server?.url ?? ch.url)?.host;
      final name = host == 'voe.sx'
          ? 'VOE'
          : (server?.name.trim().isNotEmpty == true
                ? server!.name.trim()
                : 'Fuente directa');
      final language = server?.language?.trim();
      final metadata = <String>[
        if (ch.year?.isNotEmpty == true) ch.year!,
        if (ch.genre?.isNotEmpty == true)
          ch.genre!.split(RegExp(r'[,|]')).first.trim()
        else
          ch.type == MediaType.movie ? 'Película' : 'Episodio',
      ];
      return HourTvMobilePlayerHeader(
        title: ch.displayName,
        subtitle: metadata.join(' · '),
        serverLabel: language?.isNotEmpty == true ? '$name · $language' : name,
        castConnected: _castConnected,
        sourceReady: _vc?.value.isInitialized == true && _err == null,
        onBack: () => Navigator.pop(context),
        onCast: () => unawaited(_openRealCast()),
        onServer: ch.servers.length > 1
            ? () => unawaited(_showServerSelector())
            : null,
      );
    }
    if (DeviceProfile.isTv(context)) {
      return SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
          child: Row(
            children: [
              const _HourPlayerBadge(),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  ch.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              TvFocusable(
                onTap: () => Navigator.maybePop(context),
                autofocus: false,
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  height: 48,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  decoration: BoxDecoration(
                    color: const Color(0xDD171719),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.close_rounded, color: Colors.white),
                      SizedBox(width: 8),
                      Text(
                        'Salir de reproducción',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.black87, Colors.transparent],
        ),
      ),
      child: IconButtonTheme(
        data: const IconButtonThemeData(
          style: ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(EdgeInsets.all(6)),
          ),
        ),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Volver',
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      if (ch.type == MediaType.live) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: _hourRed,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'LIVE',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 8,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Flexible(
                        child: Text(
                          ch.displayName,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  if (ch.epgLine != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        ch.epgLine!,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )
                  else if (ch.group != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        ch.group!,
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Picture-in-Picture',
              icon: const Icon(
                Icons.picture_in_picture_alt_rounded,
                color: Colors.white,
              ),
              onPressed: () => unawaited(_enterPictureInPicture()),
            ),
            if (DeviceProfile.isDesktop(context))
              IconButton(
                tooltip: 'Pantalla completa',
                icon: const Icon(Icons.fullscreen_rounded, color: Colors.white),
                onPressed: () {
                  final controller = _cc;
                  if (controller == null) return;
                  if (controller.isFullScreen) {
                    controller.exitFullScreen();
                  } else {
                    controller.enterFullScreen();
                  }
                },
              ),
            if (!DeviceProfile.isTv(context)) _castButton(),
            IconButton(
              tooltip: 'Audio, subtítulos, calidad y aspecto',
              icon: const Icon(Icons.tune_rounded, color: Colors.white),
              onPressed: () => unawaited(_showPlayerOptions()),
            ),

            if (ch.type == MediaType.live)
              IconButton(
                tooltip: 'Todos los canales',
                icon: Icon(
                  _showList
                      ? Icons.close_rounded
                      : Icons.format_list_bulleted_rounded,
                  color: Colors.white,
                ),
                onPressed: () => setState(() => _showList = !_showList),
              ),
            IconButton(
              tooltip: ch.isFavorite
                  ? 'Quitar de Mi lista'
                  : 'Guardar en Mi lista',
              icon: Icon(
                ch.isFavorite
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_outline_rounded,
                color: _hourRed,
              ),
              onPressed: () async {
                final fav = await StorageService.toggleFavorite(ch);
                if (!mounted) return;
                setState(() {});
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      fav ? 'Guardado en Mi lista' : 'Eliminado de Mi lista',
                    ),
                    duration: const Duration(seconds: 1),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _ov() => Positioned.fill(
    child: GestureDetector(
      onTap: () => setState(() => _showList = false),
      child: Container(
        color: Colors.black87,
        child: Center(
          child: Container(
            width: double.infinity,
            height: MediaQuery.of(context).size.height * 0.7,
            margin: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: _hourSurface,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      const Text(
                        'Todos los canales',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        widget.allChannels.length.toString(),
                        style: const TextStyle(color: _hourMuted),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: widget.allChannels.length,
                    itemBuilder: (ctx, i) {
                      final ch = widget.allChannels[i];
                      final cur = i == _idx;
                      return ListTile(
                        autofocus: cur,
                        onTap: () {
                          setState(() {
                            _idx = i;
                            _showList = false;
                          });
                          unawaited(_playChannel(ch));
                        },
                        leading: ch.logo != null
                            ? CachedNetworkImage(
                                fadeInDuration: Duration.zero,
                                fadeOutDuration: Duration.zero,
                                imageUrl: ch.logo!,
                                memCacheWidth: 720,
                                width: 40,
                                height: 40,
                                fit: BoxFit.contain,
                                errorWidget: (a, b, c) => _in(ch),
                              )
                            : _in(ch),
                        title: Text(
                          ch.displayName,
                          style: TextStyle(
                            color: cur ? _hourRed : Colors.white,
                            fontSize: 14,
                            fontWeight: cur ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                        subtitle: (ch.epgLine ?? ch.group) != null
                            ? Text(
                                ch.epgLine ?? ch.group!,
                                style: const TextStyle(
                                  color: _hourMuted,
                                  fontSize: 11,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              )
                            : null,
                        trailing: cur
                            ? const Icon(
                                Icons.play_arrow,
                                color: _hourRed,
                                size: 20,
                              )
                            : null,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  /// Salir con el boton atras de HourTV dispara `dispose()`, que ya guarda
  /// la posicion final. Pero apretar inicio o cambiar de app en el celular
  /// NO desmonta esta pantalla (sigue viva en segundo plano) -> `dispose()`
  /// nunca corria, y "Continuar viendo" se quedaba con el ultimo tick de
  /// hace hasta 10s, o directamente vacio si se salio antes del primero.
  /// `paused`/`inactive` es la señal de que la app esta dejando de verse:
  /// se guarda ahi tambien, no solo al desmontar el widget.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _persistFinalProgress();
    }
  }

  /// Guarda la posicion actual al salir del reproductor, para no perder
  /// hasta 10s de avance en "Continuar viendo" si el usuario sale antes del
  /// proximo tick periodico.
  void _persistFinalProgress() {
    final controller = _vc;
    if (controller == null || _isLive || !controller.value.isInitialized) {
      return;
    }
    final duration = controller.value.duration;
    if (duration <= Duration.zero) return;
    unawaited(
      savePlaybackPosition(
        _currentChannel,
        positionMs: controller.value.position.inMilliseconds,
        durationMs: duration.inMilliseconds,
      ),
    );
  }

  @override
  void dispose() {
    _playbackGeneration++;
    _extractionRequest?.cancel();
    _startupProgressWatchdog.dispose();
    _recoveryTimer?.cancel();
    _handoffReady.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _persistFinalProgress();
    _chromeTimer?.cancel();
    _gestureTimer?.cancel();
    _scrubMs.dispose();
    RemotePlayback.active.removeListener(_onCastChanged);
    unawaited(CastService.instance.stopDiscovery());
    _vc?.removeListener(_onVideoProgress);
    _cc?.dispose();
    final release = _releaseResolvedStream;
    _releaseResolvedStream = null;
    unawaited(_closeNativeSession(_vc, release));
    _nextEpisodeCountdown.dispose();
    _creditsMode.dispose();
    _playbackEnded.dispose();
    _screenFocus.dispose();
    if (_forcedLandscape || _forcedPortrait) {
      final appOrientations = DeviceProfile.appOrientations();
      if (_landscape) {
        // Con la rotación bloqueada, Android se queda en la orientación
        // actual si sigue permitida: toda la app quedaba en horizontal al
        // salir del reproductor. Se vuelve a vertical y luego se libera.
        unawaited(
          SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.portraitUp,
          ]).then(
            (_) => Future<void>.delayed(
              const Duration(milliseconds: 400),
              () => SystemChrome.setPreferredOrientations(appOrientations),
            ),
          ),
        );
      } else {
        SystemChrome.setPreferredOrientations(appOrientations);
      }
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }
}

/// Oferta de reanudacion para un titulo: posicion guardada + si se debe
/// reanudar automaticamente (entrada desde "Continuar viendo").
class ResumeOffer {
  final int positionMs;
  final bool autoResume;
  final String label;

  const ResumeOffer({
    required this.positionMs,
    required this.autoResume,
    required this.label,
  });
}

/// Decide si el reproductor debe ofrecer continuar un titulo:
/// - live: nunca;
/// - sin progreso guardado o <10s: no (no molesta con un dialogo inutil);
/// - ya visto (>=95%): no (reproducir de nuevo arranca del inicio);
/// - con progreso: ofrece "Continuar desde X:XX"; si [autoResume] viene
///   desde la fila "Continuar viendo", reanuda directo sin preguntar.
ResumeOffer? resumeOfferFor(Channel channel, {required bool autoResume}) {
  if (channel.type == MediaType.live) return null;
  final saved = PlaybackProgress.load(channel);
  if (saved == null) return null;
  if (saved.isCompleted) return null;
  final positionMs = saved.resumePositionMs;
  if (positionMs < 10 * 1000) return null;
  final isSeries =
      channel.type == MediaType.series || channel.forcedType == 'series';
  return ResumeOffer(
    positionMs: positionMs,
    autoResume: autoResume || isSeries,
    label: 'Continuar desde ${formatResumeClock(positionMs)}',
  );
}

/// Guarda la posicion de `channel` con los dos sistemas a la vez:
/// el nuevo (posicion absoluta por identidad estable) y el viejo
/// (progressFraction sobre recientes) para que ninguna UI existente
/// deje de ver el avance.
Future<void> savePlaybackPosition(
  Channel channel, {
  required int positionMs,
  required int durationMs,
}) async {
  if (durationMs <= 0) return;
  final fraction = (positionMs / durationMs).clamp(0.0, 1.0);
  await PlaybackProgress.save(
    channel,
    positionMs: positionMs,
    durationMs: durationMs,
  );
  await ContentStore.instance.updatePlaybackProgress(
    channel,
    fraction,
    notify: false,
  );

  final syncEngine = ProfileSyncEngine.instance;
  if (syncEngine != null) {
    final activeProfileId = StorageService.activeProfileId;
    final isCompleted = fraction >= 0.95;
    final contentKey = PlaybackProgress.contentKey(channel);
    final now = DateTime.now().toUtc();
    final sessId = 'sess_${channel.stableTitleId ?? channel.name}';

    await syncEngine.recordProgress(
      profileId: activeProfileId,
      contentKey: contentKey,
      playbackSessionId: sessId,
      titleId: channel.stableTitleId,
      positionMs: positionMs,
      durationMs: durationMs,
      fraction: fraction,
      isCompleted: isCompleted,
      lastWatchedAt: now,
      updatedAt: now,
    );

    if (isCompleted || positionMs >= 60000) {
      await syncEngine.recordHistoryEntry(
        id: '${sessId}_${now.millisecondsSinceEpoch}',
        profileId: activeProfileId,
        playbackSessionId: sessId,
        contentKey: contentKey,
        titleId: channel.stableTitleId,
        stoppedAtMs: positionMs,
        durationMs: durationMs,
        fraction: fraction,
        isCompleted: isCompleted,
        watchedAt: now,
      );
    }
  }
}

/// Reloj corto para el dialogo de reanudacion: "23:14", "1:02:03".
String formatResumeClock(int ms) {
  final total = ms ~/ 1000;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// Logs enough native-player detail to tell a source error from a resolver
/// failure without leaking signed media URLs or their query tokens.
String _safePlaybackDiagnostic(String? raw) {
  if (raw == null || raw.trim().isEmpty) return 'unknown';
  final sanitized = raw
      .replaceAll(RegExp(r'https?://[^\s)\]]+'), '[url]')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return sanitized.length <= 180
      ? sanitized
      : '${sanitized.substring(0, 180)}…';
}

/// Traduce el error crudo de ExoPlayer/Dart a algo que el usuario pueda
/// entender y accionar. Antes se pintaba `e.toString()` tal cual, o sea
/// cosas como "PlatformException(VideoError, ... ExoPlaybackException:
/// Source error, null, null)": ni el usuario sabe que hacer ni dice nada
/// sobre la causa real (cuenta vencida, canal caido, formato no soportado).
String playbackErrorMessage(String? raw) {
  final value = (raw ?? '').toLowerCase();
  if (value.isEmpty) {
    return 'No se pudo reproducir este contenido.';
  }
  if (value.contains('403') || value.contains('401')) {
    return 'El servidor rechazó la conexión. La cuenta puede haber vencido '
        'o estar en uso en otro dispositivo.';
  }
  if (value.contains('404')) {
    return 'Este enlace ya no existe en el servidor. Probá con otro '
        'servidor del mismo título.';
  }
  if (value.contains('failed host lookup') ||
      value.contains('no address associated') ||
      value.contains('socketexception') ||
      value.contains('connection refused') ||
      value.contains('network is unreachable')) {
    return 'No se pudo contactar al servidor. Revisá tu conexión a internet '
        'o si la fuente sigue activa.';
  }
  if (value.contains('timeout') || value.contains('timed out')) {
    return 'El servidor tardó demasiado en responder. Probá de nuevo o usá '
        'otro servidor.';
  }
  if (value.contains('cleartext')) {
    return 'El sistema bloqueó este servidor por usar HTTP sin cifrar.';
  }
  if (value.contains('handshake') || value.contains('certificate')) {
    return 'El certificado de seguridad del servidor no es válido.';
  }
  if (value.contains('unrecognizedinputformat') ||
      value.contains('none of the available extractors') ||
      value.contains('src_not_supported') ||
      value.contains('parsererror')) {
    return 'Este formato de video no se puede reproducir en este dispositivo.';
  }
  if (RegExp(r'\b5\d\d\b').hasMatch(value)) {
    return 'El servidor de la fuente está fallando. Probá más tarde o con '
        'otro servidor.';
  }
  return 'No se pudo reproducir este contenido. Probá con otro servidor.';
}

/// True si la URL es una pagina web (embed tipo niramirus/dood/streamtape) en
/// vez de un stream directo. Los esquemas propios (archive:, stalker:) y los
/// enlaces con extension de video conocida NO son embed.
bool isEmbedStreamUrl(String url) => CastService.isEmbedStreamUrl(url);

class _HourPlayerBadge extends StatelessWidget {
  const _HourPlayerBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: _hourRed,
        borderRadius: BorderRadius.circular(5),
      ),
      child: const Text(
        'HOURTV TV-OS',
        style: TextStyle(
          color: Colors.white,
          fontSize: 9,
          fontWeight: FontWeight.w900,
          letterSpacing: .9,
        ),
      ),
    );
  }
}

/// Reconstruye [builder] solo cuando cambia [select] del estado del video. El
/// plugin avisa la posición cada 100 ms; reconstruir por cada aviso (aunque
/// no cambie nada visible) redibujaba la pantalla 10 veces por segundo
/// encima del video y le quitaba fluidez.
class _VideoSelector<T> extends StatefulWidget {
  const _VideoSelector({
    required this.controller,
    required this.select,
    required this.builder,
  });

  final VideoPlayerController controller;
  final T Function(VideoPlayerValue value) select;
  final Widget Function(BuildContext context, VideoPlayerValue value) builder;

  @override
  State<_VideoSelector<T>> createState() => _VideoSelectorState<T>();
}

class _VideoSelectorState<T> extends State<_VideoSelector<T>> {
  late T _selected;

  @override
  void initState() {
    super.initState();
    // Eager baseline: a lazy initializer here would first run inside _changed
    // and swallow the very first state transition (including bufferingStart).
    _selected = widget.select(widget.controller.value);
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(_VideoSelector<T> old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
    // The selector may capture updated widget inputs even with the same player.
    _selected = widget.select(widget.controller.value);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final next = widget.select(widget.controller.value);
    if (next != _selected) setState(() => _selected = next);
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, widget.controller.value);
}
