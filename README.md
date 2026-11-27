<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Pipedown icon">
</p>

<h1 align="center">Pipedown</h1>

<p align="center">
  A volume slider for every app and every browser tab, in the menu bar.
</p>

<p align="center">
  <a href="https://github.com/rbnmssno/Pipedown/releases/latest"><img src="https://img.shields.io/github/v/release/rbnmssno/Pipedown?label=release&color=3fb8c9" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14.2%2B-111111?logo=apple&logoColor=white" alt="macOS 14.2 or later">
  <a href="https://github.com/rbnmssno/Pipedown/actions/workflows/build.yml"><img src="https://github.com/rbnmssno/Pipedown/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/rbnmssno/Pipedown?color=555555" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://github.com/rbnmssno/Pipedown/releases/latest/download/Pipedown.dmg"><b>Download Pipedown.dmg</b></a>
  &nbsp;·&nbsp;
  <a href="#по-русски">Русская версия</a>
</p>

<p align="center">
  <img src="docs/pipedown.png" width="620" alt="Pipedown's menu: Safari with a YouTube tab and a Twitch tab, Music and FaceTime, each with its own slider">
</p>

macOS has one volume for everything. Pipedown adds one for each thing that is playing: every app, and inside a browser every tab, so a call can be quiet while a stream in the next tab is loud. The menu shows only what is making sound right now, and nothing else.

It costs next to nothing to keep around: 0% CPU while it waits, about 0.15% while it is turning something down, and 16 MB of memory.

| Light appearance | Right-click the icon |
|---|---|
| ![The menu in the light appearance](docs/pipedown-light.png) | ![The right-click menu: Reset Everything to 100%, Open at Login, Quit Pipedown](docs/settings.png) |

## Download

[Pipedown.dmg](https://github.com/rbnmssno/Pipedown/releases/latest/download/Pipedown.dmg) for macOS 14.2 or later on Apple silicon.

The first launch needs to be allowed by hand once:

1. Open the disk image and drag Pipedown to Applications.
2. Open Pipedown. macOS refuses to run it; click Done.
3. Go to System Settings → Privacy & Security, scroll down and click Open Anyway next to the Pipedown message.

Instead of steps 2 and 3 you can clear the quarantine flag in Terminal:

```
xattr -dr com.apple.quarantine /Applications/Pipedown.app
```

Pipedown has no window and no Dock icon. It lives in the menu bar.

## What it does

- Click the icon for a slider per app that is playing. An app appears when it starts to play and goes when it has stopped.
- A browser is set tab by tab: under Safari or Chrome every playing tab has its own slider, with the site's icon and the tab's name.
- The knob shows when the pointer is on a row, as in Control Center. Click a row's picture to mute it, click again to bring the level back.
- Levels are remembered. An app keeps its level; a tab's level is kept for its site, so the next page of that site starts with it, also after a reload.
- Spotify, Music and [Wisp](https://github.com/rbnmssno/Wisp) are turned down with their own volume, so their slider and Pipedown's are one and the same.
- Right-click the icon for Reset Everything to 100%, Open at Login and Quit.
- English or Russian, following the system language.

## What macOS will ask

Pipedown asks for nothing at launch. Each question comes the first time it is needed.

| The question | When | What for |
|---|---|---|
| Control Safari or Google Chrome | A browser starts to play | To find the playing tabs and set their levels |
| Control Spotify or Music | One of them plays and the menu is opened | To read and set the app's own volume |
| System Audio Recording Only | You turn down an app that has no volume of its own | To play that app's sound back quieter. Nothing is recorded or kept |

Tab levels also need one setting in the browser itself, because the level is set inside the page:

- Safari: Settings → Advanced → Show features for web developers, then Settings → Developer → Allow JavaScript from Apple Events.
- Chrome: View → Developer → Allow JavaScript from Apple Events.

Without it the browser gets a single slider for all its tabs. Pipedown tells you so in its menu.

## The purple dot

To turn down an app that has no volume of its own, Pipedown has to take the app's sound from the system and play it back quieter. macOS marks every app that does this with a purple dot in the menu bar, and no app can switch that mark off.

Pipedown keeps it away wherever it can:

- Browser tabs, Spotify, Music and Wisp are turned down from inside. Nothing is taken, so there is no dot.
- An app at 100% is not touched at all.
- An app that is turned down but silent, or muted all the way, shows no dot either. The dot is there only while Pipedown is actually playing a turned-down app.

## How it works

**Which apps are playing.** Core Audio keeps an object for every process that can play. Pipedown listens to that list and to each object, so it hears of every start and stop from the system and never looks by itself. A helper process is counted for the app it works for, the way Activity Monitor does it, which is how a browser's sound process becomes "Safari".

**An app's level.** For an app with no volume of its own, Pipedown makes a process tap (a macOS 14.2 API): the system hands the app's sound to the tap and keeps it away from the speakers, and a private device made of the tap and the real output plays it back multiplied by the level. The playback runs only while the app plays, and is started by the system's own "this process began to play" notice. Measured on a one-second test tone, that start loses no sample; the system's own automatic start of such a device was 0.2 s late, so it is not used. When the output device changes, the private device is rebuilt around the new one. If Pipedown quits, the taps go with it and every app is back at full volume at once.

**A tab's level.** A browser plays all its tabs through one process, so the system cannot tell them apart. Pipedown asks the browser with Apple Events which tabs it has and runs a small script in each page. The level is a multiplier under the page's own volume: the page's `volume` property is replaced with one that remembers what the page asked for and gives the player that value times the level. The page reads back what it wrote, so its own volume slider keeps working and never fights the level. A page loses the level when it reloads; while a browser is playing, its tabs of sites with a remembered level are looked over every two seconds and fresh pages get theirs back. A silent browser is left alone.

**An app's own volume.** Spotify and Music keep their volume in a scriptable property, and Wisp takes a volume command. Pipedown sets those instead of touching the sound.

**The network.** One kind of request: a site's icon, fetched once per site from the address the page names and kept in `~/Library/Caches/app.pipedown.Pipedown`.

Two things macOS has no public call for are asked the way the system's own tools do it, each with a fallback: which app a helper process works for, and whether the permission to take apps' sound has been given (without it the system hands over silence while still holding the app back, so an app is never tapped before the answer is yes).

## Limits

- Nothing goes above 100%.
- A player inside a frame from another site, and a page that makes sound without a player (some games), cannot be reached from the page. If none of a browser's playing tabs can be reached, the browser gets one slider of its own.
- Browsers built on Chrome (Brave, Edge, Arc, Vivaldi, Opera, Yandex Browser) are addressed the same way as Chrome but have not been tried.
- Sounds of the system itself (alerts, Siri) belong to no app and are not listed.

## Building

You need Xcode 26 (it compiles the icon) or the Command Line Tools with Swift 5.9 or later.

```
scripts/build.sh
```

This makes `dist/Pipedown.app` and `dist/Pipedown.dmg`. A copy you build yourself opens without the Gatekeeper step. Release disk images are built by GitHub Actions from the tagged source.

Each build is signed ad hoc, which makes macOS ask for its permissions again after every rebuild. Run `scripts/make-signing-identity.sh` once to avoid that: it creates a self-signed certificate in a keychain of its own inside the project (`signing/`, ignored by git), and the build uses it from then on.

Development switches:

```
Pipedown --log                    # print what happens
Pipedown --sources                # every process Core Audio knows, and who is playing
Pipedown --tabs                   # the playing tabs of the open browsers
Pipedown --self-test FILE         # a tone too quiet to hear through a tap at 25%; writes what came out
Pipedown --open-menu 4            # the app as usual; its menu opens by itself for four seconds
Pipedown --showcase FILE --open-menu 4   # the pictures above: made-up sources on a stage of its own
```

The self-test and the showcase need the app's own permissions, so start them as the app: `open -n dist/Pipedown.app --args --self-test /tmp/pipedown.txt`. The binary is `dist/Pipedown.app/Contents/MacOS/Pipedown`.

## Uninstalling

Quit Pipedown from its right-click menu and delete the app. To remove what it kept:

```
defaults delete app.pipedown.Pipedown
rm -rf ~/Library/Caches/app.pipedown.Pipedown
```

Its permissions are listed in System Settings → Privacy & Security under Automation and under Screen & System Audio Recording.

## По-русски

Pipedown — регулятор громкости в строке меню: свой ползунок у каждого приложения и у каждой вкладки браузера. Звонок можно сделать тише, а стрим в соседней вкладке громче. В меню только то, что играет прямо сейчас. Интерфейс на русском или английском, по языку системы.

Ресурсов почти не тратит: 0% процессора, пока ждёт, около 0,15%, пока что-то приглушает, и 16 МБ памяти.

<p align="center">
  <img src="docs/pipedown-ru.png" width="620" alt="Меню Pipedown: Safari с вкладками YouTube и Twitch, «Музыка» и FaceTime, у каждого свой ползунок">
</p>

### Установка

[Скачать Pipedown.dmg](https://github.com/rbnmssno/Pipedown/releases/latest/download/Pipedown.dmg). Нужна macOS 14.2 или новее на Apple silicon.

Первый запуск нужно один раз разрешить вручную:

1. Открой образ и перетащи Pipedown в «Программы».
2. Запусти Pipedown. macOS откажется его открывать, нажми «Готово».
3. Открой «Системные настройки» → «Конфиденциальность и безопасность», прокрути вниз и нажми «Всё равно открыть» рядом с сообщением о Pipedown.

Вместо шагов 2 и 3 можно снять карантин в Терминале:

```
xattr -dr com.apple.quarantine /Applications/Pipedown.app
```

У Pipedown нет окна и значка в Dock, он живёт в строке меню.

### Что умеет

- По клику на значок — ползунок у каждого приложения, которое играет. Приложение появляется, когда начинает играть, и уходит, когда замолчало.
- Браузер настраивается по вкладкам: под Safari или Chrome у каждой играющей вкладки свой ползунок, с иконкой сайта и названием вкладки.
- Бегунок появляется, когда курсор на строке, как в Пункте управления. Клик по иконке в строке выключает звук, повторный возвращает.
- Уровни запоминаются: у приложения свой, у вкладки — для её сайта, так что следующая страница этого сайта начнёт с него, и после перезагрузки тоже.
- Spotify, «Музыка» и [Wisp](https://github.com/rbnmssno/Wisp) приглушаются своей собственной громкостью: их ползунок и ползунок Pipedown — одно и то же.
- По правой кнопке на значке: «Вернуть всё на 100%», «Запускать при входе» и «Выйти».

### Что спросит macOS

При запуске Pipedown ничего не просит. Каждый вопрос появляется, когда он впервые нужен:

- управлять Safari или Google Chrome — когда браузер начал играть: чтобы найти играющие вкладки и менять их громкость;
- управлять Spotify или «Музыкой» — когда один из них играет и открыто меню: чтобы читать и менять громкость самого приложения;
- запись звука системы — когда убавляешь приложение, у которого нет своей громкости: чтобы проиграть его звук тише. Ничего не записывается и не сохраняется.

Для громкости вкладок в самом браузере нужна одна настройка, потому что громкость меняется внутри страницы:

- Safari: Настройки → Дополнения → «Показывать функции для веб-разработчиков», затем Настройки → Разработчик → «Разрешить JavaScript из Apple Events»;
- Chrome: Вид → Разработчикам → «Разрешить JavaScript из событий Apple».

Без неё у браузера один ползунок на все вкладки. Pipedown подскажет об этом в меню.

### Фиолетовая точка

Чтобы убавить приложение, у которого нет своей громкости, Pipedown забирает его звук у системы и проигрывает тише. Любую программу, которая так делает, macOS помечает фиолетовой точкой в строке меню, и отключить эту метку приложение не может.

Pipedown обходится без неё везде, где возможно:

- вкладки браузеров, Spotify, «Музыка» и Wisp приглушаются изнутри — звук не забирается, точки нет;
- приложение на 100% Pipedown не трогает вообще;
- приглушённое, но молчащее приложение и приложение, выключенное в ноль, точку тоже не дают. Она горит, только пока Pipedown действительно играет приглушённое приложение.

Как это устроено, ограничения, сборка из исходников и удаление описаны выше в английской части.

---

Pipedown is a personal project. [MIT license](LICENSE).
