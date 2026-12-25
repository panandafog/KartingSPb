"""Run python3 Scripts/support-site.py after editing either bundled policy."""
from html import escape
from pathlib import Path
from shutil import copyfile

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "docs"
EMAIL = "panandafog@gmail.com"
ISSUES = "https://github.com/panandafog/KartingSPb/issues"

SUPPORT = {
    "ru": (
        "Поддержка", "Конфиденциальность",
        "Картинг СПб — бесплатное независимое приложение для просмотра и анализа заездов на картодромах Санкт-Петербурга. Мы не представляем клубы и сервисы хронометража.",
        "Связаться с разработчиком",
        "Укажите клуб, экран, версию приложения и iOS. Если пропал результат, добавьте дату и примерное время заезда. Не присылайте пароль, код входа, QR-код или данные других людей.",
        "Можно ли смотреть результаты без входа?",
        "Да. Выберите клуб и откройте общедоступные заезды. Для личной истории может потребоваться вход в сервис клуба.",
        "Что делать, если профиль или результат неверный?",
        "Напишите разработчику о неверном сопоставлении профилей. Для исправления исходного протокола обратитесь в клуб.",
        "Как удалить данные с телефона?",
        "В профиле откройте настройки и выберите «Удалить данные с устройства». Вы выйдете из всех клубов. Аккаунты и результаты в сервисах клубов сохранятся.",
        "Предложить улучшение на GitHub", "Обсуждения публичные. По личным вопросам пишите на почту."
    ),
    "en": (
        "Support", "Privacy",
        "Karting SPb is a free, independent app for viewing and analyzing kart races in Saint Petersburg. We do not represent the clubs or timing services.",
        "Contact the developer",
        "Include the club, screen, app version and iOS version. For missing results, include the race date and approximate start time. Never send passwords, sign-in codes, QR codes or other people’s personal information.",
        "Can I view results without signing in?",
        "Yes. Choose a club to browse public races. Personal race history may require signing in to the club’s service.",
        "What if a result or profile is incorrect?",
        "Email the developer about incorrect profile matches. Contact the club to correct the original race results.",
        "How do I remove local data?",
        "Open Settings from Profile and choose “Delete data from this device”. This signs you out of all clubs. Your accounts and results remain with the providers.",
        "Suggest a feature on GitHub", "Discussions are public. Please use email for private matters."
    )
}


def policy(lang):
    text = (ROOT / f"Karting/Resources/Privacy-{lang}.md").read_text()
    heading, *blocks = text.strip().split("\n\n")
    body = []
    for block in blocks:
        tag = "h2" if block.startswith("## ") else "p"
        body.append(f"<{tag}>{escape(block.removeprefix('## '))}</{tag}>")
    return heading.removeprefix("# "), "\n".join(body)


def render(lang, privacy):
    support, label, intro, contact, help_text, *items = SUPPORT[lang]
    brand = "Картинг СПб" if lang == "ru" else "Karting SPb"
    prefix = "en/" if lang == "en" else ""
    other, name = ("ru", "Русский") if lang == "en" else ("en", "English")
    suffix = "privacy/" if privacy else ""
    out = SITE / prefix / suffix
    out.mkdir(parents=True, exist_ok=True)
    root = "../" * len(out.relative_to(SITE).parts) or "./"
    home = root + prefix
    switch = root + ("en/" if lang == "ru" else "") + suffix
    title, body = policy(lang)
    if not privacy:
        title = support
        body = f'<p>{intro}</p>\n<section><h2>{contact}</h2><p>{EMAIL}</p><p>{help_text}</p></section>'
        for question, answer in zip(items[:-2:2], items[1:-2:2]):
            body += f"\n<h2>{question}</h2><p>{answer}</p>"
        body += f'\n<p><a href="{ISSUES}">{items[-2]}</a></p><p>{items[-1]}</p>'
    body = body.replace(EMAIL, f'<a href="mailto:{EMAIL}">{EMAIL}</a>')
    (out / "index.html").write_text(f"""<!doctype html>
<html lang="{lang}">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{brand} · {label if privacy else support}</title>
<link rel="icon" href="{root}helmet.svg">
<link rel="stylesheet" href="{root}style.css">
<header>
<a class="brand" href="{home}"><img width="42" height="42" alt="" src="{root}helmet.svg">{brand}</a>
<a href="{switch}" lang="{other}" hreflang="{other}">{name}</a>
</header>
<nav><a href="{home}">{support}</a><a href="{home}privacy/">{label}</a></nav>
<main>
<h1>{title}</h1>
{body}
</main>
<footer><a href="{home}">{support}</a><a href="{home}privacy/">{label}</a></footer>
</html>
""")


copyfile(ROOT / "AppIcon.icon/Assets/Helmet.svg", SITE / "helmet.svg")
for language in SUPPORT:
    render(language, False)
    render(language, True)
