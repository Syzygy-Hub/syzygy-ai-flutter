/// The lower-cased runs of letters and digits in [text]. Not exported.
Set<String> wordsIn(String text) => {
      for (final match
          in RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(text))
        match[0]!.toLowerCase(),
    };
