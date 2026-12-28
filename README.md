# نبرة · Nabra

مساعد صوتي للآيفون بالعربي والإنجليزي: بتحكي، بيشوف الشاشة، وبينفّذ بكل التطبيقات. مجاني بالكامل: بدون API وبدون مفتاح وبدون اشتراك.
مستقل عن OpenAI وSkydive.

## كل الهاتف، بدون كمبيوتر

بدك iOS 27، ووضع المطوّر والواي فاي شغالين.

1. بنبرة: **كل الهاتف** ← **ابدأ الاقتران**.
2. الإعدادات ← الخصوصية والأمان ← وضع المطوّر ← **Pair with Nabra**، واكتب الرمز يلي بيوصلك بإشعار.
3. ارجع لنبرة: **وصّل**، ووافق على الـ VPN المحلي. أول مرة بينزّل 20MB من ملفات آبل.
4. الميكروفون، وقول مثلاً «افتح واتساب».

- الـ VPN ما بيطلع من الجهاز، بس بيوقف أي VPN تاني. بينطفي بعد 5 دقايق بدون استعمال.
- الكتابة بالعربي بتمر بالحافظة، وiOS ممكن يسألك تسمح باللصق.
- Qwen بيرجّع نبرة للواجهة كل خطوة، لأن الآيفون بيمنع المعالج الرسومي بالخلفية. نماذج آبل بتكمّل بالخلفية بحد معين.
- ملف الاقتران بيعطي تحكم كامل بالهاتف. لا تشاركه مع حدا.
- هالوضع مو مقبول بالـ App Store. للاستعمال الشخصي عن طريق TestFlight.

## النماذج المجانية

| النموذج | وين بيشتغل | عربي | شو بدك |
|---|---|---|---|
| Apple Private Cloud | سيرفرات آبل، بحد يومي | عبر ترجمة على الجهاز | موافقة آبل على حساب المطوّر |
| Apple Intelligence | الآيفون | عبر ترجمة على الجهاز | تفعيله، ولغة آيفون مدعومة |
| Qwen 3.5 (4B أو 2B) | الآيفون، بدون إنترنت | مباشرة | تنزيل مرة وحدة |

«تلقائي» بيختار الأقوى الجاهز على جهازك، وإذا فشل بينتقل للي بعده.

آبل ما بتدعم العربي بـ Apple Intelligence لهلق. إذا الآيفون لغته عربي، غالباً ما بيشتغل، ووقتها استعمل Qwen.

### طلب Apple Private Cloud

1. اشترك بـ App Store Small Business Program.
2. اطلب الصلاحية من https://developer.apple.com/private-cloud-compute/
3. بعد الموافقة شغّل TestFlight مع خيار `apple_cloud`. لا تفعّله قبلها: التطبيق بيوقع.

## TestFlight

مرة وحدة:

1. **App Store Connect** ← Users and Access ← Integrations ← App Store Connect API: اعمل مفتاح بصلاحية **Admin** (التوقيع التلقائي على السيرفر بيحتاجها)، ونزّل ملف `.p8`.
2. **developer.apple.com** ← Identifiers: سجّل App ID، مثلاً `com.malekalhamwe.nabra`.
3. **App Store Connect** ← Apps ← + ← New App، وبنفس الـ App ID.
4. بالمستودع: Settings ← Secrets and variables ← Actions.

| النوع | الاسم | القيمة |
|---|---|---|
| Variable | `APP_ID` | مثلاً `com.malekalhamwe.nabra` |
| Secret | `APPLE_TEAM_ID` | من صفحة Membership |
| Secret | `ASC_KEY_ID` | Key ID |
| Secret | `ASC_ISSUER_ID` | Issuer ID |
| Secret | `ASC_KEY_P8` | محتوى ملف `.p8` كامل |

وبعدها كل مرة: Actions ← TestFlight ← Run workflow. النسخة بتوصل على TestFlight بعد معالجة آبل.

لا تحط ملف `.p8` بالمستودع أبداً.

## الميزات

- **تعليم مهمة:** اعملها مرة بالمتصفح، وبعدها قول اسمها. الخطوات بتنعاد مباشرة بدون نموذج، وإذا تغيّرت الصفحة بيكمّل النموذج. كلمات السر ما بتنسجل.
- **ذاكرة:** «تذكر إني نباتي»، «انسى إني نباتي». محفوظة على الجهاز بس، والمواقع ما بتقدر تكتب فيها.
- **Dynamic Island:** الخطوة الحالية، وزر وقف، وأزرار الموافقة.
- **جدولة:** «كل يوم 8 لخصلي الأخبار». iOS ما بيسمح لتطبيق يشتغل لحاله بوقت محدد، فبيوصلك إشعار وبضغطة بيبلّش. للتشغيل بدون ضغطة: الاختصارات ← أتمتة ← Run a task in Nabra.
- **كلام سريع:** بيبلّش يفكر قبل ما تخلص الجملة، وفيك تقاطعه بأي لحظة. «وقف» فورية.

## الأمان

الفحص برّا النموذج وبيقرأ اسم الزر الحقيقي: الإرسال والحذف والنماذج بدها موافقتك، والدفع وكلمات السر بتعملهم بإيدك.

## الكود

- `Core/`: العقل، Swift صافي مع اختباراته. `swift test --package-path Core`
- `App/Sources/Brain`: النماذج والترجمة. نموذج جديد = حالة جديدة بـ `Brain`.
- `App/Sources/Drivers`: التحكم بالمتصفح.
- `App/Sources/Phone` و`Tunnel/`: الاقتران والتحكم بكل الهاتف.
- `Direct/`: الاتصال بخدمات الهاتف وقراءة الشاشة، Rust.
- `Widget/`: الـ Dynamic Island.

للبناء على ماك: `cd Direct && cargo build --release --lib --target aarch64-apple-ios`، وبعدها `brew install xcodegen && xcodegen generate && open Nabra.xcodeproj` (Xcode 27).

## شكر

- اللمس والاقتران والنفق: [Autopilot](https://github.com/droidrun/ios-autopilot) من droidrun، MIT.
- قراءة الشاشة: [Freefall](https://github.com/senoldogann/freefall) من Senol Dogan، MIT.
- الاتصال: [idevice](https://github.com/jkcoxson/idevice) من Jackson Coxson، MIT.

الرخص بمجلد `Licenses/`.
