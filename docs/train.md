# Train tab

A 3-week chest-focused plan (4 days a week, 45 minutes, no heavy lower-back work) built into the app so it can use
the band. Code: `ios/BandLab/Training/` (plan, suggestion engine, drawings, coach) and `ios/BandLab/UI/Train*.swift`.

## Workout
- Plan days A–D rotate (A → B → C → D). Week 1 has one set fewer on every exercise. Any exercise can be swapped
  (a best match is suggested from the same muscle group), skipped, moved, or added; each has a stick-figure drawing
  (faded = start, solid = finish, red arrow = direction) and a "How to" video search.
- Every set has a weight and rep target. Rating a set (Easy 3+ reps left, Medium 1–2, Hard 0, Failed) checks it off,
  starts the rest timer and moves the next target up, down or keeps it. The next workout starts from the last one:
  all sets at the top of the range or mostly easy means up 5 lb (dumbbells, cables) or 10 lb (machines); missing the
  range means a small drop. Logic: `TrainMath.base` / `TrainMath.advice` in `TrainEngine.swift`.
- Readiness from last night's recovery, sleep, resting HR and HRV (vs the 14 nights before): green, push the last
  chest set; yellow, presses stop at Medium; red, one set fewer on each exercise (can be undone).

## Band data used
- Live heart rate during the workout (live mode is switched on while a workout runs). Every live second is already
  kept in `live_hr`, so the workout reads its heart rate from there: nothing is lost if the app is closed mid-workout.
- Per set: peak heart rate in the 90 s before it was checked off, and the drop in the first minute of rest.
- Per workout: average and max HR, minutes in zones (HeartZones), strain (the app's day-strain formula applied to the
  workout's minutes) and calories (Keytel heart-rate formula, never below resting burn).
- Rest timer: the band buzzes when rest is over (and a phone notification fires if the app is in the background).

## Progress and food
- Hard sets per muscle this week vs the plan, best set per exercise (first → best), history with each workout's heart
  rate chart, morning weigh-ins with a 7-day average and the calorie rule (aim −0.5 to −1 lb a week: gaining → −150
  kcal; losing over 1.5 lb a week after week 1 → +150). The latest weigh-in also updates the profile weight.
- 16:8 eating window, full macros for the day (calories, protein, carbs, fat), steps and day strain from DayTracker.
- Steps come from the band's own step counter when it still reports them, and otherwise from the iPhone's pedometer
  (`Pedometer`, `CMPedometer`), counting from the start of the day. `DayTracker` merges the two into `DayLive.steps`
  (with `stepsFromPhone` flagging the source), so every "today" step figure — the Today tab, the Fitness view and the
  Train Movement card — shows it; the Movement card adds "iPhone" to its label when the iPhone is the source. After
  the firmware data lock the band stops reporting steps, so the iPhone becomes the source. `Pedometer` starts at app
  launch and nudges `DayTracker` once on its first reading of the day. Needs Apple's Motion & Fitness permission
  (`NSMotionUsageDescription`), which the alarm already uses.
- Food logging is AI-assisted and free: type a meal like "plate of pasta bolognese" and Apple's on-device model
  (Foundation Models, iOS 26 + Apple Intelligence) estimates the macros — no network, no API key, no cost. If you've added a Gemini key (More ▸ AI coach), the page
uses Gemini for sharper estimates instead, falling back to the on-device model when offline. You can
  edit the estimate before logging. `FoodAI` wraps the model and reports `available`/`unavailableReason`; when it is
  off the page falls back to the learned quick-adds and typed numbers. There is no fixed quick-add list: the
  `FREQUENT` row is your most-logged foods (`TrainCoach.frequentFoods`), each re-logged with its remembered macros.
  Every entry is a `FoodItem` (name, macros, day); today's items show under `LOGGED TODAY` and can be removed one by
  one. `FoodDay` (the per-day total) decodes older saved days that had only kcal and protein.
- Barcode scanning: "Scan a barcode" opens a live camera scanner (`BarcodeScannerSheet`, VisionKit
  `DataScannerViewController`, on device) and looks the code up on Open Food Facts — a free, open database, no account
  or API key (`FoodLookup`). Only the barcode number is sent; no personal data. The lookup returns per-serving and/or
  per-100 g macros; `ScannedFoodEditor` lets you pick servings (or grams) and logs the scaled macros through the same
  `logFood`. Not found / offline falls back to the typed/AI entry. Needs camera permission (`NSCameraUsageDescription`).
- Food photo: "Food photo" (beside the scanner) estimates macros from a picture. Camera capture uses `CameraPicker`
  (UIImagePickerController); the library uses SwiftUI `PhotosPicker` (runs out of process, no library permission).
  The image is downscaled and re-encoded (`UIImage.foodUploadJPEG`, ~1024 px, which also strips any EXIF/GPS) and
  sent to Gemini (`GeminiClient.estimateFood(photo:)`, inline base64, no personal context). Needs a Gemini key —
  there is no on-device photo fallback; the button is disabled without one.

## Storage
Table `train (kind, key, json)` in `bandlab.sqlite`: kinds `workout`, `draft`, `body`, `food`, `foodlog`, `prefs`. It
is part of the normal database backup and stays on the phone. Train's network calls are the barcode lookup (only the
scanned number, to Open Food Facts) and — when a Gemini key is set — the Food page's macro estimates, which send the
typed meal or the chosen photo to Google (see the AI coach below). With no key, estimates run on Apple's on-device
model and nothing leaves the phone. (The AI coach in More makes its own network call — see below.)

## AI coach
Ask training, nutrition, recovery and supplement questions in plain language and get answers from Google's
Gemini. Reached from More ▸ AI coach ▸ "Ask the coach" (`AskCoachView`, `CoachChat`). Opt-in: it needs a free
Gemini API key from aistudio.google.com/apikey, pasted once in More ▸ AI coach and kept in the iOS Keychain
(`CoachKeychain`) — never in the app's code, the SQLite store, or a backup. The client (`GeminiClient`) calls the
v1beta `generateContent` REST API with the key in the `x-goog-api-key` header, defaults to the fast
`gemini-flash-lite-latest` model and auto-discovers a current model via ListModels if that name 404s. The same key and
client also power the Food page's macro estimates (`GeminiClient.estimateFood` for typed meals and `estimateFood(photo:)`
for photos → `MacroGuess`): with a key set, the Food page uses Gemini for typed meals (and photos) and falls back to
Apple's on-device model offline or when no key is set (photos have no on-device fallback). Your questions and the running chat are
sent to Google; with "Let the coach see my data" on (More ▸ AI coach, default on, `CoachChat.shareData`),
`CoachContext.summary()` also sends a short, non-identifying summary of recovery, sleep, food and training so the
answers fit the person — never a name or birth date. Gemini's free tier may use what is sent to improve Google's
products, so the switch turns it off to keep questions generic. Food estimates send only the typed meal or the photo
you pick (no personal context). Gemini's free tier may use inputs to improve Google's products, so the screen warns
you to keep anything private out of it.

## Tests
The Foundation-only files (`TrainPlan`, `TrainEngine`, `TrainDrawing*`) compile without SwiftUI, so the suggestion
rules, weekly targets, readiness levels, heart-rate maths and drawings are checked by `tests/train/main.swift`
(the command to run it is at the top of the file; any Swift 5.9+ toolchain, Linux included).
