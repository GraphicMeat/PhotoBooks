#!/usr/bin/env python3
"""Fails when a String Catalog key lacks one of the app's languages.

Checks every .xcstrings file of the app and its packages: each key that is
meant to be translated needs a translated value in all 9 languages, and each
translation uses the same arguments as the English text. Skipped: the empty
key, stale keys (no code uses them) and keys marked shouldTranslate false.

Usage: scripts/check-string-catalogs.py [catalog ...]
"""
import json
import re
import sys
from pathlib import Path

LANGUAGES = ["en", "de", "fr", "es", "it", "ja", "ko", "zh-Hans", "pt-BR"]
ROOT = Path(__file__).resolve().parent.parent
SPECIFIER = re.compile(r"%(?:(\d+)\$)?(#@[A-Za-z0-9_]+@|[-+ 0#]*\d*(?:\.\d+)?(?:ll|l|h|hh|q|z|t|j|L)?[@dfiuxXoscpgeEaA])|%%")


def catalogs():
    found = sorted(ROOT.glob("App/*.xcstrings")) + sorted(ROOT.glob("Packages/*/Sources/*/*.xcstrings"))
    return [p for p in found if ".build" not in p.parts]


def arguments(value, substitutions):
    """The (position, type) pairs a text formats."""
    found = set()
    next_position = 1
    for match in SPECIFIER.finditer(value):
        if match.group(0) == "%%":
            continue
        explicit, spec = match.group(1), match.group(2)
        if explicit:
            position = int(explicit)
        else:
            position = next_position
            next_position += 1
        if spec.startswith("#@"):
            name = spec[2:-1]
            substitution = substitutions.get(name)
            if substitution is None:
                found.add((position, "missing substitution " + name))
                continue
            found.add((substitution.get("argNum", position), substitution.get("formatSpecifier", "?")))
        else:
            found.add((position, re.sub(r"^[-+ 0#]*\d*(?:\.\d+)?", "", spec)))
    return found


def texts(localization):
    """Every text of a localization: (label, value, substitutions)."""
    substitutions = localization.get("substitutions", {})
    unit = localization.get("stringUnit")
    if unit is not None:
        yield "", unit, substitutions
    for kind, cases in localization.get("variations", {}).items():
        for case, nested in cases.items():
            for label, inner, subs in texts(nested):
                yield f"{kind}.{case}{label}", inner, {**substitutions, **subs}


def check(path):
    problems = []
    name = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
    catalog = json.loads(path.read_text(encoding="utf-8"))
    source = catalog.get("sourceLanguage", "en")
    for key, entry in catalog.get("strings", {}).items():
        if key == "" or entry.get("extractionState") == "stale" or entry.get("shouldTranslate") is False:
            continue
        localizations = entry.get("localizations", {})
        english = localizations.get(source)
        if english is None:
            expected = arguments(key, {})
        else:
            all_english = list(texts(english))
            expected = set().union(*(arguments(u.get("value", ""), s) for _, u, s in all_english))
        for language in LANGUAGES:
            localization = localizations.get(language)
            if localization is None:
                if language != source:
                    problems.append(f"{name}: {key!r} has no {language}")
                continue
            found = list(texts(localization))
            if not found:
                problems.append(f"{name}: {key!r} has no {language} text")
            used = set()
            for label, unit, substitutions in found:
                where = f"{language}{'.' + label if label else ''}"
                # Xcode marks English it extracted itself as "new".
                if not unit.get("value") or (unit.get("state") != "translated" and language != source):
                    problems.append(f"{name}: {key!r} {where} is not translated")
                args = arguments(unit.get("value", ""), substitutions)
                used |= args
                if not args <= expected:
                    problems.append(f"{name}: {key!r} {where} formats {sorted(args)}, English {sorted(expected)}")
            if used != expected:
                problems.append(f"{name}: {key!r} {language} formats {sorted(used)}, English {sorted(expected)}")
    return problems


def main():
    paths = [Path(p).resolve() for p in sys.argv[1:]] or catalogs()
    problems = [problem for path in paths for problem in check(path)]
    for problem in problems:
        print(problem)
    print(f"{len(paths)} catalogs, {len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
