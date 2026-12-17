#!/usr/bin/env python3
"""Fails when a String Catalog key lacks one of the app's languages.

Checks every .xcstrings file of the app and its packages: each key that is
meant to be translated needs a translated value in all 9 languages, complete
plural cases, and the same arguments as the English text (the rules are in
`check`). Skipped: the empty key, stale keys (no code uses them) and keys
marked shouldTranslate false.

Usage: scripts/check-string-catalogs.py [catalog ...]
"""
import json
import re
import sys
from pathlib import Path

LANGUAGES = ["en", "de", "fr", "es", "it", "ja", "ko", "zh-Hans", "pt-BR"]
# Languages whose plural rules have a `one` category; ja, ko and zh-Hans only have `other`.
ONE = {"en", "de", "fr", "es", "it", "pt-BR"}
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


def texts(localization, label=""):
    """Every text of a localization: (label, unit, substitutions)."""
    substitutions = localization.get("substitutions", {})
    unit = localization.get("stringUnit")
    if unit is not None:
        yield label, unit, substitutions
    for kind, cases in localization.get("variations", {}).items():
        for case, nested in cases.items():
            for inner_label, inner, subs in texts(nested, f"{label}.{kind}.{case}" if label else f"{kind}.{case}"):
                yield inner_label, inner, {**substitutions, **subs}


def missing_cases(variations, language):
    """Plural categories a variation set lacks: `other` always, `one` where
    the language has it."""
    plural = variations.get("plural")
    if plural is None:
        return []
    needed = ["other"] + (["one"] if language in ONE else [])
    return [case for case in needed if case not in plural]


def variation_sets(localization, label=""):
    """Every `variations` dict in a localization, nested ones too."""
    variations = localization.get("variations", {})
    if variations:
        yield label, variations
    for kind, cases in variations.items():
        for case, nested in cases.items():
            yield from variation_sets(nested, f"{label}.{kind}.{case}" if label else f"{kind}.{case}")


def full_text(english):
    """English as it reads for most counts: its `other` cases."""
    found = list(texts(english))
    for label, unit, subs in found:
        if all(part == "other" for part in label.split(".")[1::2]):
            return unit, subs
    return found[0][1], found[0][2]


def check_unit(unit, where, language, source, problems):
    # Xcode marks English it extracted itself as "new".
    if not unit.get("value") or (unit.get("state") != "translated" and language != source):
        problems.append(f"{where} is not translated")


def check(path):
    """Rules, for each key that is meant to be translated:
    - every language has a text, and every text is translated and not empty;
    - plural variations hold `other`, and `one` in languages that have it
      (zero, two, few and many are optional);
    - each text, each plural case included, formats exactly the arguments of
      the English text for most counts (its `other` cases). A case may not
      drop the number: to write it out, use a substitution;
    - substitutions follow the same rules for their cases and state, but
      their cases may omit `%arg`: they are fragments such as "is" or "are",
      and the number appears elsewhere in the text.
    """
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
            unit, subs = full_text(english)
            expected = arguments(unit.get("value", ""), subs)
        for language in LANGUAGES:
            prefix = f"{name}: {key!r} {language}"
            localization = localizations.get(language)
            if localization is None:
                if language != source:
                    problems.append(f"{name}: {key!r} has no {language}")
                continue
            found = list(texts(localization))
            if not found:
                problems.append(f"{prefix} has no text")
            for label, variations in variation_sets(localization):
                for case in missing_cases(variations, language):
                    problems.append(f"{prefix}{'.' + label if label else ''} lacks plural.{case}")
            checked = set()
            for label, unit, substitutions in found:
                where = f"{prefix}{'.' + label if label else ''}"
                check_unit(unit, where, language, source, problems)
                args = arguments(unit.get("value", ""), substitutions)
                if args != expected:
                    problems.append(f"{where} formats {sorted(args)}, English {sorted(expected)}")
                for sub_name, substitution in substitutions.items():
                    if sub_name in checked:
                        continue
                    checked.add(sub_name)
                    sub_where = f"{prefix} substitution {sub_name}"
                    for case in missing_cases(substitution.get("variations", {}), language):
                        problems.append(f"{sub_where} lacks plural.{case}")
                    for case_label, case_unit, _ in texts(substitution):
                        check_unit(case_unit, f"{sub_where}.{case_label}", language, source, problems)
    return list(dict.fromkeys(problems))


def main():
    paths = [Path(p).resolve() for p in sys.argv[1:]] or catalogs()
    problems = [problem for path in paths for problem in check(path)]
    for problem in problems:
        print(problem)
    print(f"{len(paths)} catalogs, {len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
