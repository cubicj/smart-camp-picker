# Smart Camp Picker

[![Nexus Mods](https://img.shields.io/badge/Nexus%20Mods-Smart%20Camp%20Picker-orange)](https://www.nexusmods.com/monsterhunterwilds/mods/4036)

Automatically picks the closest camp when accepting a quest, using navmesh distances that account for terrain, elevation, and actual travel paths.

## Features

- Selects the nearest camp based on actual in-game travel distance
- Navmesh distance data for all 5 field stages
- Covers all 52 camps on every map, including unlockable pop-up camps
- Handles multi-target quests (considers all target monsters)
- Filters out town departure points
- Toggle on/off via REFramework menu

## How It Works

The mod uses shipped walking distances right away. It measures distances on the current map a little at a time during ordinary play. Opening a quest or fast travel screen measures all remaining areas on the current map in one pass. Measured distances replace the shipped values once they cover the camps the mod needs to compare. On a new map, the game keeps its default base camp selected until the mod has measured distances for that quest during a visit.

The **Smart Camp Picker** menu shows measurement progress. **Reset collected data** clears those measurements so the mod can collect them again. The mod stores collected data in `<game folder>/reframework/data/SmartCampPicker/collected/`.

## Requirements

- [REFramework](https://www.nexusmods.com/monsterhunterwilds/mods/93)

## Installation

1. Install REFramework if you haven't already
2. Extract the mod archive into your Monster Hunter Wilds game directory
3. File structure:
   - `<game folder>/reframework/autorun/smart_camp_picker.lua`
   - `<game folder>/reframework/autorun/smart_camp_picker/`
   - `<game folder>/reframework/data/SmartCampPicker/navmesh_distances/stage_*.json`

## Usage

The mod is enabled by default. To toggle:

1. Open REFramework menu (`Insert` key)
2. Find **Smart Camp Picker** section
3. Check/uncheck **Enabled**

## Credits

Inspired by [Auto-Select Nearest Camp](https://www.nexusmods.com/monsterhunterwilds/mods/3030) by Armarui.

## License

[MIT](LICENSE)

## Author

**JCubic** — [Nexus Mods](https://www.nexusmods.com/monsterhunterwilds/mods/4036)
