import 'color.dart';

import 'dynamic_palettes.dart';
import 'types.dart';

class Im4Palette {
  static const int blackIndex = 0;
  static const int whiteIndex = 1;

  static int blackIndexFor(PaletteProfile profile) {
    if (profile.isDynamic) {
      return Im4DynamicPalette.blackGlobalIndexFor(profile);
    }
    return switch (profile) {
      PaletteProfile.mono => 1,
      PaletteProfile.master4 => 3,
      PaletteProfile.master8 => 2,
      PaletteProfile.grayscale8 => 7,
      PaletteProfile.master16 => 2,
      PaletteProfile.grayscale16 => 15,
      PaletteProfile.master32 => 3,
      PaletteProfile.grayscale32 => 31,
      PaletteProfile.master64 => 7,
      PaletteProfile.rgb4096 => 0x000,
      _ => throw Im4InvalidInputException(
        'Palette profile $profile is not fixed',
      ),
    };
  }

  static int whiteIndexFor(PaletteProfile profile) {
    if (profile.isDynamic) {
      return Im4DynamicPalette.whiteGlobalIndexFor(profile);
    }
    return switch (profile) {
      PaletteProfile.mono => 0,
      PaletteProfile.master4 => 0,
      PaletteProfile.master8 => 0,
      PaletteProfile.grayscale8 => 0,
      PaletteProfile.master16 => 0,
      PaletteProfile.grayscale16 => 0,
      PaletteProfile.master32 => 0,
      PaletteProfile.grayscale32 => 0,
      PaletteProfile.master64 => 0,
      PaletteProfile.rgb4096 => 0xfff,
      _ => throw Im4InvalidInputException(
        'Palette profile $profile is not fixed',
      ),
    };
  }

  static List<Im4Color> colorsFor(PaletteProfile profile) {
    if (profile.isDynamic) {
      return Im4DynamicPalette.colorsFor(profile);
    }
    return switch (profile) {
      PaletteProfile.mono => mono,
      PaletteProfile.master4 => master4,
      PaletteProfile.master8 => master8,
      PaletteProfile.grayscale8 => grayscale8,
      PaletteProfile.master16 => master16,
      PaletteProfile.grayscale16 => grayscale16,
      PaletteProfile.master32 => master32,
      PaletteProfile.grayscale32 => grayscale32,
      PaletteProfile.master64 => master64,
      PaletteProfile.rgb4096 => rgb4096,
      _ => throw Im4InvalidInputException(
        'Palette profile $profile is not fixed',
      ),
    };
  }

  /// The colour of a document palette entry: a profile colour id for a
  /// fixed profile, an index into [Im4DynamicPalette.global512] for a
  /// dynamic one.
  static Im4Color colorOfEntry(PaletteProfile profile, int entry) {
    final colors = profile.isDynamic
        ? Im4DynamicPalette.global512
        : colorsFor(profile);
    if (entry < 0 || entry >= colors.length) {
      throw Im4InvalidInputException(
        'Palette entry $entry is outside ${profile.name}',
      );
    }
    return colors[entry];
  }

  /// Every colour with 4 bits per channel; entry `0xRGB` is
  /// (R×17, G×17, B×17).
  static final List<Im4Color> rgb4096 = List<Im4Color>.unmodifiable(
    List<Im4Color>.generate(4096, (entry) {
      final r = (entry >> 8) * 17, g = ((entry >> 4) & 15) * 17;
      final b = (entry & 15) * 17;
      return Im4Color(0xff000000 | (r << 16) | (g << 8) | b);
    }),
  );

  static const List<Im4Color> mono = [
    Im4Color(0xffffffff),
    Im4Color(0xff000000),
  ];

  static const List<Im4Color> master4 = [
    Im4Color(0xffffffff),
    Im4Color(0xffc0c0c0),
    Im4Color(0xFF565656),
    Im4Color(0xff000000),
  ];

  static const List<Im4Color> master8 = [
    Im4Color(0xffffffff),
    Im4Color(0xFF8D8D8D),
    Im4Color(0xff000000),
    Im4Color(0xFFFE2400),
    Im4Color(0xFFF1D100),
    Im4Color(0xFF47C000),
    Im4Color(0xFF3D69FF),
    Im4Color(0xFF7900FF),
  ];

  static const List<Im4Color> grayscale8 = [
    Im4Color(0xffffffff),
    Im4Color(0xffdbdbdb),
    Im4Color(0xffb6b6b6),
    Im4Color(0xff919191),
    Im4Color(0xff6d6d6d),
    Im4Color(0xff484848),
    Im4Color(0xff242424),
    Im4Color(0xff000000),
  ];

  static const List<Im4Color> master16 = [
    Im4Color.fromARGB(255, 255, 255, 255),
    Im4Color.fromARGB(255, 164, 164, 164),
    Im4Color.fromARGB(255, 0, 0, 0),
    Im4Color.fromARGB(255, 209, 30, 1),
    Im4Color.fromARGB(255, 98, 14, 1),
    Im4Color.fromARGB(255, 255, 132, 0),
    Im4Color.fromARGB(255, 123, 64, 0),
    Im4Color.fromARGB(255, 241, 209, 0),
    Im4Color.fromARGB(255, 144, 124, 2),
    Im4Color.fromARGB(255, 65, 176, 0),
    Im4Color.fromARGB(255, 40, 110, 0),
    Im4Color.fromARGB(255, 127, 220, 255),
    Im4Color.fromARGB(255, 0, 58, 255),
    Im4Color.fromARGB(255, 0, 34, 150),
    Im4Color.fromARGB(255, 106, 0, 227),
    Im4Color.fromARGB(255, 47, 0, 100),
  ];

  static const List<Im4Color> grayscale16 = [
    Im4Color(0xffffffff),
    Im4Color(0xffeeeeee),
    Im4Color(0xffdddddd),
    Im4Color(0xffcccccc),
    Im4Color(0xffbbbbbb),
    Im4Color(0xffaaaaaa),
    Im4Color(0xff999999),
    Im4Color(0xff888888),
    Im4Color(0xff777777),
    Im4Color(0xff666666),
    Im4Color(0xff555555),
    Im4Color(0xff444444),
    Im4Color(0xff333333),
    Im4Color(0xff222222),
    Im4Color(0xff111111),
    Im4Color(0xff000000),
  ];

  static const List<Im4Color> master32 = [
    Im4Color.fromARGB(255, 255, 255, 255),
    Im4Color.fromARGB(255, 179, 179, 179),
    Im4Color.fromARGB(255, 102, 102, 102),
    Im4Color.fromARGB(255, 0, 0, 0),

    Im4Color.fromARGB(255, 255, 176, 163),
    Im4Color.fromARGB(255, 255, 85, 65),
    Im4Color.fromARGB(255, 254, 36, 0),
    Im4Color.fromARGB(255, 98, 14, 1),

    Im4Color.fromARGB(255, 255, 179, 99),
    Im4Color.fromARGB(255, 255, 132, 0),
    Im4Color.fromARGB(255, 197, 102, 1),
    Im4Color.fromARGB(255, 142, 73, 0),

    Im4Color.fromARGB(255, 245, 222, 91),
    Im4Color.fromARGB(255, 241, 209, 0),
    Im4Color.fromARGB(255, 181, 157, 2),
    Im4Color.fromARGB(255, 120, 105, 2),

    Im4Color.fromARGB(255, 149, 218, 118),
    Im4Color.fromARGB(255, 71, 192, 0),
    Im4Color.fromARGB(255, 40, 110, 0),
    Im4Color.fromARGB(255, 29, 79, 0),

    Im4Color.fromARGB(255, 196, 241, 255),
    Im4Color.fromARGB(255, 1, 195, 255),
    Im4Color.fromARGB(255, 3, 141, 184),
    Im4Color.fromARGB(255, 1, 109, 143),

    Im4Color.fromARGB(255, 117, 150, 255),
    Im4Color.fromARGB(255, 0, 58, 255),
    Im4Color.fromARGB(255, 2, 46, 202),
    Im4Color.fromARGB(255, 0, 34, 150),

    Im4Color.fromARGB(255, 215, 178, 255),
    Im4Color.fromARGB(255, 178, 135, 255),
    Im4Color.fromARGB(255, 133, 61, 255),
    Im4Color.fromARGB(255, 47, 0, 100),
  ];

  static const List<Im4Color> grayscale32 = [
    Im4Color(0xffffffff),
    Im4Color(0xfff7f7f7),
    Im4Color(0xffefefef),
    Im4Color(0xffe6e6e6),
    Im4Color(0xffdedede),
    Im4Color(0xffd6d6d6),
    Im4Color(0xffcecece),
    Im4Color(0xffc5c5c5),
    Im4Color(0xffbdbdbd),
    Im4Color(0xffb5b5b5),
    Im4Color(0xffadadad),
    Im4Color(0xffa5a5a5),
    Im4Color(0xff9c9c9c),
    Im4Color(0xff949494),
    Im4Color(0xff8c8c8c),
    Im4Color(0xff848484),
    Im4Color(0xff7b7b7b),
    Im4Color(0xff737373),
    Im4Color(0xff6b6b6b),
    Im4Color(0xff636363),
    Im4Color(0xff5a5a5a),
    Im4Color(0xff525252),
    Im4Color(0xff4a4a4a),
    Im4Color(0xff424242),
    Im4Color(0xff393939),
    Im4Color(0xff313131),
    Im4Color(0xff292929),
    Im4Color(0xff212121),
    Im4Color(0xff181818),
    Im4Color(0xff101010),
    Im4Color(0xff080808),
    Im4Color(0xff000000),
  ];

  static const List<Im4Color> master64 = [
    Im4Color.fromARGB(255, 255, 255, 255),
    Im4Color.fromARGB(255, 217, 217, 217),
    Im4Color.fromARGB(255, 179, 179, 179),
    Im4Color.fromARGB(255, 138, 139, 138),
    Im4Color.fromARGB(255, 111, 111, 111),
    Im4Color.fromARGB(255, 79, 79, 79),
    Im4Color.fromARGB(255, 36, 36, 36),
    Im4Color.fromARGB(255, 0, 0, 0),

    Im4Color.fromARGB(255, 255, 176, 163),
    Im4Color.fromARGB(255, 255, 154, 137),
    Im4Color.fromARGB(255, 255, 85, 65),
    Im4Color.fromARGB(255, 254, 36, 0),
    Im4Color.fromARGB(255, 209, 30, 1),
    Im4Color.fromARGB(255, 145, 21, 0),
    Im4Color.fromARGB(255, 98, 14, 1),
    Im4Color.fromARGB(255, 69, 10, 0),

    Im4Color.fromARGB(255, 255, 179, 99),
    Im4Color.fromARGB(255, 255, 168, 85),
    Im4Color.fromARGB(255, 255, 147, 51),
    Im4Color.fromARGB(255, 255, 132, 0),
    Im4Color.fromARGB(255, 228, 118, 1),
    Im4Color.fromARGB(255, 197, 102, 1),
    Im4Color.fromARGB(255, 142, 73, 0),
    Im4Color.fromARGB(255, 123, 64, 0),

    Im4Color.fromARGB(255, 247, 229, 114),
    Im4Color.fromARGB(255, 245, 222, 91),
    Im4Color.fromARGB(255, 241, 209, 0),
    Im4Color.fromARGB(255, 223, 193, 2),
    Im4Color.fromARGB(255, 203, 177, 1),
    Im4Color.fromARGB(255, 181, 157, 2),
    Im4Color.fromARGB(255, 144, 124, 2),
    Im4Color.fromARGB(255, 120, 105, 2),

    Im4Color.fromARGB(255, 183, 230, 155),
    Im4Color.fromARGB(255, 149, 218, 118),
    Im4Color.fromARGB(255, 109, 205, 75),
    Im4Color.fromARGB(255, 71, 192, 0),
    Im4Color.fromARGB(255, 65, 176, 0),
    Im4Color.fromARGB(255, 54, 148, 1),
    Im4Color.fromARGB(255, 40, 110, 0),
    Im4Color.fromARGB(255, 29, 79, 0),

    Im4Color.fromARGB(255, 196, 241, 255),
    Im4Color.fromARGB(255, 171, 233, 255),
    Im4Color.fromARGB(255, 127, 220, 255),
    Im4Color.fromARGB(255, 1, 195, 255),
    Im4Color.fromARGB(255, 0, 182, 238),
    Im4Color.fromARGB(255, 1, 170, 223),
    Im4Color.fromARGB(255, 3, 141, 184),
    Im4Color.fromARGB(255, 1, 109, 143),

    Im4Color.fromARGB(255, 145, 170, 255),
    Im4Color.fromARGB(255, 117, 150, 255),
    Im4Color.fromARGB(255, 59, 100, 255),
    Im4Color.fromARGB(255, 0, 58, 255),
    Im4Color.fromARGB(255, 2, 51, 225),
    Im4Color.fromARGB(255, 2, 46, 202),
    Im4Color.fromARGB(255, 1, 40, 176),
    Im4Color.fromARGB(255, 0, 34, 150),

    Im4Color.fromARGB(255, 215, 178, 255),
    Im4Color.fromARGB(255, 178, 135, 255),
    Im4Color.fromARGB(255, 154, 101, 255),
    Im4Color.fromARGB(255, 133, 61, 255),
    Im4Color.fromARGB(255, 121, 0, 255),
    Im4Color.fromARGB(255, 105, 2, 221),
    Im4Color.fromARGB(255, 83, 1, 175),
    Im4Color.fromARGB(255, 47, 0, 100),
  ];
}

class Im4DynamicPalette {
  static const List<Im4Color> global512 = DynamicPalettes.global512;

  static final Map<PaletteProfile, Map<int, int>> _reverseMaps = {};
  static final Map<PaletteProfile, List<Im4Color>> _colorsByProfile = {};

  static List<int> indicesFor(PaletteProfile profile) {
    return switch (profile) {
      PaletteProfile.dynamicGlobal8 => DynamicPalettes.dynamicGlobal8Indices,
      PaletteProfile.dynamicGlobal16 => DynamicPalettes.dynamicGlobal16Indices,
      PaletteProfile.dynamicGlobal32 => DynamicPalettes.dynamicGlobal32Indices,
      PaletteProfile.dynamicGlobal64 => DynamicPalettes.dynamicGlobal64Indices,
      PaletteProfile.dynamicGlobal128 =>
        DynamicPalettes.dynamicGlobal128Indices,
      PaletteProfile.dynamicGlobal256 =>
        DynamicPalettes.dynamicGlobal256Indices,
      PaletteProfile.dynamicGlobal512 =>
        DynamicPalettes.dynamicGlobal512Indices,
      _ => throw Im4InvalidInputException(
        'Palette profile $profile is not dynamic',
      ),
    };
  }

  static List<Im4Color> colorsFor(PaletteProfile profile) {
    return _colorsByProfile.putIfAbsent(profile, () {
      final indices = indicesFor(profile);
      return List<Im4Color>.unmodifiable(
        indices.map((index) => global512[index]),
      );
    });
  }

  static int? profileColorIdForGlobalIndex(
    PaletteProfile profile,
    int globalIndex,
  ) {
    if (!profile.isDynamic) return null;
    if (globalIndex < 0 || globalIndex >= global512.length) return null;
    return _reverseMapFor(profile)[globalIndex];
  }

  static int globalIndexForProfileColorId(
    PaletteProfile profile,
    int profileColorId,
  ) {
    final indices = indicesFor(profile);
    if (profileColorId < 0 || profileColorId >= indices.length) {
      throw Im4InvalidPayloadException(
        'Dynamic palette color id out of range: $profileColorId',
      );
    }
    return indices[profileColorId];
  }

  static int whiteGlobalIndexFor(PaletteProfile profile) {
    return _globalIndexForColor(profile, const Im4Color(0xffffffff), 'white');
  }

  static int blackGlobalIndexFor(PaletteProfile profile) {
    return _globalIndexForColor(profile, const Im4Color(0xff000000), 'black');
  }

  static Map<int, int> _reverseMapFor(PaletteProfile profile) {
    return _reverseMaps.putIfAbsent(profile, () {
      final indices = indicesFor(profile);
      return {for (var i = 0; i < indices.length; i++) indices[i]: i};
    });
  }

  static int _globalIndexForColor(
    PaletteProfile profile,
    Im4Color color,
    String label,
  ) {
    final wanted = color.toARGB32();
    final indices = indicesFor(profile);
    for (var i = 0; i < indices.length; i++) {
      final globalIndex = indices[i];
      if (global512[globalIndex].toARGB32() == wanted) {
        return globalIndex;
      }
    }
    throw Im4InvalidInputException(
      'Dynamic palette $profile has no $label color',
    );
  }
}
