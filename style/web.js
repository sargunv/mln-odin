// What the style package imports in a browser, as the module `mln_intl`: the locale
// services of `Intl` (expression_locale_js.odin).

// For `imports` of sys/web/module.js's `start`; engine/web.js's `engineImports` has
// them too.
export function styleImports(module) {
  // Each `Intl.NumberFormat` made, by its settings.
  const formats = new Map();
  let failure = "";

  // Makes an `Intl` object for the first of the tags that `Intl` accepts, or for the
  // default locale.
  const construct = (Type, tags, options) => {
    for (const tag of tags) {
      if (!tag) continue;
      try {
        return new Type(tag, options);
      } catch {
        // The next one, or the default locale.
      }
    }
    return new Type(undefined, options);
  };
  // What `make` returns, or `none` when it throws.
  const attempt = (none, make) => {
    try {
      return make();
    } catch (error) {
      failure = String(error);
      return none;
    }
  };

  return {
    mln_intl: {
      collator_make: (...values) =>
        attempt(0, () => {
          const numeric = values.pop();
          const [tag, fallback, sensitivity, collation, caseFirst] = texts(module, values);
          const options = { usage: "sort", sensitivity };
          if (collation) options.collation = collation;
          if (caseFirst) options.caseFirst = caseFirst;
          if (numeric >= 0) options.numeric = numeric !== 0;
          return module.store(construct(Intl.Collator, [tag, fallback], options));
        }),
      collator_resolved(collator) {
        const { locale, collation, caseFirst, numeric } = module.objects[collator].resolvedOptions();
        return module.putText([locale, collation, caseFirst, numeric].join("\n"));
      },
      collator_compare: (collator, ...values) => module.objects[collator].compare(...texts(module, values)),
      number_format: (number, tag, tagSize, fallback, fallbackSize, style, subject, subjectSize, min, max) =>
        attempt(0, () => {
          const [locale, otherwise, named] = texts(module, [
            tag,
            tagSize,
            fallback,
            fallbackSize,
            subject,
            subjectSize,
          ]);
          const key = [locale, style, named, min, max].join("\n");
          let format = formats.get(key);
          if (!format) {
            const options = [
              { style: "decimal" },
              { style: "currency", currency: named },
              { style: "unit", unit: named, unitDisplay: "short" },
            ][style];
            if (min >= 0) options.minimumFractionDigits = min;
            if (max >= 0) options.maximumFractionDigits = max;
            options.roundingMode = "halfEven";
            format = construct(Intl.NumberFormat, [locale, otherwise], options);
            formats.set(key, format);
          }
          return module.putText(format.format(number));
        }),
      intl_error: () => module.putText(failure),
    },
  };
}

// The texts at `values`, which has a pointer and a size for each.
function texts(module, values) {
  const decoded = [];
  for (let i = 0; i < values.length; i += 2) decoded.push(module.text(values[i], values[i + 1]));
  return decoded;
}
