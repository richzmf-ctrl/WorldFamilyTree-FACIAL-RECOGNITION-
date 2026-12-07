# World Family Tree

An iPhone / iPad app for building your **World Family Tree**. It combines your GEDCOM tree with on-device face recognition of your relatives, the "Jarvis" research agent that finds famous connections, tree combining when two trees share common ancestors, and DNA tools in the style of FamilyTreeDNA.

## Download & install (Sideloadly)

1. Download **`WorldFamilyTree.ipa`** from the [latest release](../../releases/tag/latest).
   Each push to `main` or a `claude/**` branch rebuilds it automatically (GitHub Actions → *Build IPA*).
2. Open **Sideloadly** on your Mac or PC and plug in your iPhone.
3. Drag `WorldFamilyTree.ipa` into Sideloadly, enter your Apple ID and press **Start**.
4. On the iPhone: **Settings → General → VPN & Device Management** → trust your Apple ID.
   On iOS 16+ you also need to turn on **Settings → Privacy & Security → Developer Mode**.
5. With a free Apple ID the app must be re-signed every 7 days. Sideloadly can do this automatically.

Requires iOS 16 or later.

## Features

### 🌳 Family tree
- Import GEDCOM (`.ged`) from Ancestry, FamilySearch, MyHeritage, FamilyTreeDNA, Gramps and others. You can also *Open in…* a `.ged` file from the Files app.
- Shows the **exact relationship to you** for everyone, the way Ancestry does: 3rd cousin twice removed, half-sibling, 2nd great-grandmother, great-aunt, brother-in-law, wife of your 1st cousin, and so on, plus the common ancestors.
- Profiles with parents, spouses, children, siblings, notes, haplogroups and tagged faces.
- A 5-generation pedigree chart that you can re-centre on anyone.
- Add and edit people and relatives, then export back to GEDCOM.

### 🧑‍🤝‍🧑 Face scan — powered by [face_recognition](https://github.com/ageitgey/face_recognition)
- Upload a photo or video, take one with the camera, or use **Live Scan**.
- Detects **every face** with Apple Vision.
- Encodes each face with the **same dlib models face_recognition uses**: 5-point landmark alignment, then the 128-d ResNet encoding, which scores 99.38% on LFW. dlib is compiled natively into the app, and the models ship inside the IPA.
- Compares encodings like `face_recognition.face_distance`. A distance ≤ 0.6 is a match (the library's default tolerance). Each match shows a **live confidence percentage** and the raw distance.
- Faces you tagged before this engine was added are re-encoded automatically.
- Tag a face once (pick someone in your tree or add a new person). After that, the app recognizes that relative in new photos, videos and the live camera, and can send Jarvis to research them.

### 🤖 Jarvis — researches everyone, automatically
- Starts by itself when you open the app and after you import a GEDCOM. You don't need to tap anything.
- **Researches every person, not just famous ones.** Jarvis matches each ancestor to public genealogy records on **WikiTree** (30M+ profiles of ordinary people), scoring name, birth/death years, birthplace and parents' names. It then pulls in their documented parents, grandparents, great-grandparents, spouses and children, and keeps researching every new person it adds.
- People who may still be living are never searched.
- Walks your ancestors and matches them against public **Wikidata** records of notable people. Each match gets a confidence score from name, birth/death years, sex and parents' names.
- High-confidence matches are confirmed automatically. Others wait in *Needs your review*.
- For each confirmed famous ancestor, Jarvis pulls in their documented **parents and children**, merges anyone already in your tree, and keeps climbing that line. This turns up famous cousins, aunts and uncles, each with their exact relationship to you.
- **Combine trees:** import someone else's GEDCOM and Jarvis finds the people the two trees share (common ancestors first). It merges them at the threshold you choose and keeps researching the combined tree.
- One-tap record searches for every person: FamilySearch, WikiTree, Find a Grave, Ancestry and the web.

### 🧬 DNA (FamilyTreeDNA-style)
- A **shared cM → relationship** estimator, with ranges based on the Shared cM Project.
- Imports **Family Finder match CSVs** (and Ancestry / MyHeritage / 23andMe-style exports).
- Highlights the ancestral surnames you share with each match.
- Links a match to a person in your tree and checks whether the DNA **fits the tree relationship**.
- **Y-DNA and mtDNA** haplogroups: shows your direct paternal and maternal lines and lists the relatives who should share them, which helps you choose who to test.

## Privacy by design
Face data never leaves the phone. Faces are only matched against relatives **you** tag. The app does not search the internet to identify people from their faces. Jarvis only sends names, years and places of deceased people in your tree to the public WikiTree and Wikidata APIs.

## Building from source
```
brew install xcodegen
./scripts/fetch_dependencies.sh   # dlib + face_recognition models (checksummed)
xcodegen generate
open WorldFamilyTree.xcodeproj
```
