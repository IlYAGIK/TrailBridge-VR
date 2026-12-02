# Changelog

All notable changes to TrailBridge VR are documented here.

## 0.2.5 — 2026-12-02

- Add Steam Game lists two more games as verified in the headset, and the README lists them too:
  Arizona Sunshine® VR 2 and Arizona Sunshine® VR Remake.
- Setup downloads Wine 11.10 again. Its archive was renamed on the Wine builds' release page, so
  the old link failed and Setup asked to check the internet connection. The file and its
  checksum are unchanged.
- VTOL VR keeps the single render pass it ships with, and its clouds stay behind the cockpit.
  With one render pass per eye the clouds were drawn over the cockpit. Both eyes are still drawn.
  A game that an earlier version switched is set back the next time the app starts it.

## 0.2.4 — 2026-11-30

- OpenVR Support installs OpenComposite as the bottle's runtime when a game such as Half-Life:
  Alyx imports a Valve internal accessor missing from OpenComposite. Games using Unity's
  `XRSDKOpenVR.dll` can still use DLL replacement when `VRHeadsetView` is their only missing
  internal accessor.
- Turning off OpenVR Support or deleting the last runtime-mode profile in a bottle restores
  previous OpenVR runtime paths. Setup can reuse runtime files left by an earlier installation
  when it recognizes them as managed.
- Runtime-mode Play can restore a missing or damaged OpenComposite cache from the installed
  runtime. Play and uninstall preserve user-owned `opencomposite.ini` files.
- Runtime-mode launches log an installation message only when repair changes files.
- Half-Life: Alyx now starts in VR by default and gets the missing assertion-suppression flags at
  launch. An explicit `-novr` choice is respected.
- An OpenVR game whose image OpenComposite passes flipped no longer leaves the headset black. The
  OpenXR runtime accepts a layer image rect with a negative extent, and the streamer shows that
  image the right way up; before, the runtime rejected every such frame.
- When the runtime rejects a layer's image rect, the session log says once which rect and image
  size the game sent.
- The OpenXR runtime keeps a frame's head pose fixed from the first time the game asks for it until
  the game submits the frame, and tags the frame for the headset with exactly that pose. Before, a
  game that asks several times per frame, as OpenVR games do through OpenComposite, could see the
  head move within one frame, and the headset could correct the picture from a newer pose than the
  one it was drawn with, which can show as judder when the head turns. The frame trace has a new
  last column, `quest_pose_timestamp`, with the pose each submitted frame was tagged with.
- The OpenXR runtime accepts a swapchain with more than one mip level: the game gets images with
  the levels it asked for, and level 0 is copied for the headset. OpenComposite asks for the mip
  levels of the game's own texture, and the runtime refused such a swapchain, so The Thrill of the
  Fight stopped at its first overlay with "Cannot create DX texture swap chain: err -1".
- The OpenXR runtime accepts BC1 (DXT1) swapchains for quad layers. OpenComposite copies an OpenVR
  overlay into a swapchain of the overlay texture's own format, and The Thrill of the Fight's BC1
  overlay stopped the game with "Cannot create DX texture swap chain: err -26". Such a swapchain is
  only sampled and copied, and like every quad layer it is not shown in the headset yet.
- Half-Life: Alyx draws characters' eyes in their own colors. Its eye shader reads its constant
  buffer past the end; Direct3D 11 returns zero there, but the Direct3D 11 layer read whatever
  memory followed, which painted the eyes green or red. For `hlvr.exe`, a constant buffer read past
  the size the shader declares now returns zero: a workaround, since the declared size stands in
  for the bound size, which the shader cannot see.
- For a game that names Unreal Engine as its engine in OpenXR, the Direct3D 11 layer reports that any
  shader can choose the viewport and render-target slice. Unreal Engine 5's instanced stereo needs
  that; without it such games closed at start with "Unable to use Instanced Stereo Rendering". Unity
  games, and games that reach OpenXR through OpenComposite, keep the multipass path.
- Controller bindings that name an input's parent path, as Unreal Engine 5 games do for the
  trigger and grip (`.../input/trigger`), are accepted as OpenXR 1.0 allows. Before, one such path
  made the runtime refuse a game's whole Quest Touch binding, and the game had no hands and no
  buttons. A valid input with nothing of the action's type is left unbound instead of refusing
  the whole binding. A trigger or grip read as a button now presses at 0.55 and releases below
  0.45, so holding it near half travel no longer flickers. The session log says which suggested
  bindings were refused or left unbound, and why.
- Over Wi-Fi, a headset that sends nothing for five seconds now counts as gone, and the session
  waits for it to connect again; before, that waited until its connection timed out, half a minute
  or more. When ALVR on the connected headset is restarted, the session connects to it again within
  seconds; before, its announcements were ignored while the old connection lasted.
- GORN 2 is switched to one render pass per eye before every launch, as VTOL VR is; without it the
  right eye stays black. The game's original OpenVRSettings.asset is kept beside it. These fixes now
  change the copy of the game that the launch starts, also when it sits in a folder below the game
  folder, as in some folders added by hand, and never write through a symbolic link.
- The Thrill of the Fight is switched to one render pass per eye before every launch too; without
  it the right eye stays black.
- Saved session logs, metrics and diagnostic reports, and the logs of Wine commands, are named
  TrailBridgeVR instead of BasaltVR.
- The Direct3D 11 layer keeps a game's vertex or index buffer bound while the game also binds that
  buffer for writing in the pixel shader, as DXVK does. Before, every such draw was skipped without
  a message.
- The Direct3D 11 layer draws from the index and vertex buffers a game passes even when the game
  created them without those bind flags, as DXVK does. Unity's Graphics.RenderPrimitivesIndexed
  can take such an index buffer, and every draw from it was skipped. GORN 2 draws its enemies'
  bodies this way; they were invisible and now show in the headset.
- Play brings an environment's DXMT files up to date with the app, as it already did for the OpenXR
  runtime. Before, a DXMT fix in a new build reached an environment only through "Prepare", which is
  offered only while an environment is not ready yet.
- The app's short lists of actions, such as a game's "…", Save in the session log and Change on the
  Stream page, open in a popover instead of a pull-down menu. On macOS 27 such a menu sometimes
  left the window without mouse and keyboard input, with the spinning cursor, until another app came
  to the front, and the chosen action never ran.
- Add Steam Game lists four more games as verified in the headset: Electrician Simulator VR, already
  among the README's tested games, and Gunman Contracts - Stand Alone, Beat Saber and SUPERHOT VR,
  which the README now lists too.
- Add Steam Game lists nine more games as verified in the headset, and the README lists them too:
  GERONIMO, GORN, GORN 2, HARD BULLET, Paint the Town Red VR, Fruit Ninja VR 2, Voxel Project VR,
  The Thrill of the Fight - VR Boxing and Half-Life: Alyx.

## 0.2.3 — 2026-11-27

- Add Steam Game lists Tactical Assault VR and The Elder Scrolls V: Skyrim VR as verified in the
  headset, and the README lists them among the tested games.
- The Library marks a verified game as verified also when its profile starts it through
  `steam.exe -applaunch`, as Add Steam Game saves games it knows no executable of.
- Stopping a session no longer gives the hint that Wine crashed. The stop takes Wine's server down,
  and Steam's Wine process reported that as a crash; now only output that reaches the app before
  the stop counts.

## 0.2.2 — 2026-11-25

- Every Steam game starts in the headset, not only the verified ones. A profile made by Add Steam
  Game for any other game used to run `steam.exe -applaunch APP_ID`: Steam then started the game
  without the session's environment, so the OpenXR runtime could not reach the streamer, the
  headset stayed black and the session ended at once. TrailBridge now starts the game's own
  executable, chosen from Steam's launch options in `appinfo.vdf` or from the game folder, with
  `SteamAppId` set. Existing profiles need no change.
- The session log says why a session stays headless: the OpenXR runtime names the missing
  environment, DXMT build or connection, and the app adds a hint when the started file ends within
  seconds, as a launcher that opens the game separately does.
- Setup checks for GStreamer, which Wine uses to play videos in games, and links to the official
  package. Diagnostic reports include its status and version when available. Games can still
  start without it, with one warning per game session in the log.
- The session log shows the first occurrence of each known harmless GStreamer warning and totals
  its repeats when the output closes. Diagnostic reports include repeat counts during a session,
  and recordings keep the full output and final counts.
- Each session keeps an excerpt of the game's own log, where the reason for a black headset often
  is: Electrician Simulator VR ran and sent frames while only its `Player.log` said that it could
  not decode its video. When the session ends, TrailBridge reads a Unity player's `Player.log`
  (`output_log.txt` in older versions) or an Unreal game's `Saved/Logs` and keeps the last 200
  lines and every line that reports an error, with personal data replaced. If Wine could not be
  stopped, the excerpt is still kept and marked as possibly incomplete. The excerpt opens from the
  session in Recent Sessions, is listed on the Diagnostics page and can be included in the
  diagnostic report; it stays on the Mac.
- Diagnostic redaction covers more Steam ID formats, hides full names in account fields and shows
  a game folder outside the Wine C: drive as `[game folder]`.
- When a session ends, the session log gives a short hint for errors whose cause is known, found
  in the game's own log or output or in Wine's output: a video the game could not play, pointing
  to Setup when GStreamer is missing; OpenVR that could not start, pointing to the game's OpenVR
  Support for OpenComposite; OpenXR the game could not start; and a Wine crash. Each hint is given
  once, and the diagnostic report lists the hints of recent sessions. GStreamer's harmless
  warnings never give one, nor does Unity's refused first request for OpenXR 1.1 when the game's
  runtime connects after it.
- The README lists Electrician Simulator VR among the tested games and the diagnostics among the
  features.

## 0.2.1 — 2026-11-15

- Setup recognises Rosetta 2 on every macOS version: the check now runs Intel code, as
  `arch -x86_64` does, instead of looking for a file that newer macOS versions keep elsewhere.
- The README shows screenshots of the app.

## 0.2.0 — 2026-11-15

The first public version of TrailBridge VR. It is built on BasaltVR: its 0.1.0 release and the
later changes on BasaltVR's main branch.

TrailBridge VR adds:

- an **Add Steam Game** wizard that creates a Wine environment, installs Steam with its official
  installer, waits for Steam's updates and adds the game to the Library; five games are marked as
  verified in a headset;
- **Add Game from Folder…**, which copies a Windows game from a folder on any disk into a new
  environment;
- a per-game fix applied before every launch (VTOL VR is switched to one render pass per eye),
  and game icons taken from the executable where there is no Steam artwork;
- OpenVR support through OpenComposite, downloaded on request and limited to tested builds;
- HEVC, quality presets from Performance to Maximum with a recommendation for the Mac in use, an
  encoder mode and per-eye sizes up to 3072 × 3280;
- a Headset page that installs the tested ALVR client and Google's Android platform tools;
- reconnection over USB or Wi-Fi without restarting the game, trusted Wi-Fi headsets and better
  bitrate adaptation;
- game audio from the Mac's own output on macOS 14.2 or newer, or through BlackHole with guided
  setup;
- a Learning guide from a new Mac to the first game;
- a Diagnostics page with an opt-in recording per game of frame timing, the session log and
  video, and personal data removed from copied and saved logs;
- recovery when Steam hangs or its first update stalls;
- **Remove TrailBridge VR…**, which deletes what the app stored on the Mac;
- a data folder on any disk;
- a DMG with the app, the OpenXR runtime and the DXMT fork; the app is not signed by Apple and
  downloads Wine 11.10 when it is first set up;
- patches to the DXMT fork and fixes in the OpenXR runtime;
- ten interface languages, with English and Russian reviewed.

BasaltVR's own history is in the [BasaltVR repository](https://github.com/frenchbaguetteman/BasaltVR).
