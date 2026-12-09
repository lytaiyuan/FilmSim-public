Licences and credits
====================

FilmSim is free software. This directory carries the full text of every
licence the application is distributed under, because a binary that ships
without them is not licensed to be shipped.

  FilmSim-GPL-3.0.txt
      The application and the C++/Metal render engine, GPL-3.0-or-later. You
      have the right to the corresponding source code of this application:
      https://github.com/lytaiyuan/FilmSim-public

  Profiles-and-LUTs-CC-BY-SA-4.0.txt
      The 28 film and paper profiles, and the 8 baked print-preview LUTs
      derived from them, by Andrea Volpato, CC BY-SA 4.0.
      https://github.com/andreavolpato/spektrafilm
      Redistribution and derivatives must credit the author, link the
      project, and preserve that licence.

  Profiles-and-LUTs-CHANGELOG.txt
      What this application did and did not change about them. The LUTs are
      derivatives, and this file says how they were made.

  PRODUCT_PROFILES_NOTICE.md (in the bundle's SpektraResources/engine/)
      Sources for the black-and-white film and Multigrade paper profiles the
      product adds on top of spektrafilm's data.

  metal-cpp-Apache-2.0.txt
      metal-cpp, Apple's C++ bindings for Metal, Apache-2.0, compiled into
      the binary.

  libjpeg-turbo-LICENSE.md, libjpeg-turbo-README.ijg, libjpeg-turbo-FILMSIM-NOTICE.md
      libjpeg-turbo, the JPEG codec compiled into the engine, IJG /
      BSD-3-Clause.

  Fonts-OFL-1.1.txt
      The six SIL Open Font License 1.1 families embedded for frame
      typography (Gelasio, Great Vibes, Inter, JetBrains Mono, LXGW WenKai,
      Noto Serif SC). The app prefers the original design faces supplied by
      iOS and uses these only when a face is missing.

  Kaiyuan-OFL.txt
      Kaiyuan Small Seal Compat, SIL Open Font License 1.1. Used for the
      three automatic seal layouts in frame 08.

  Seal-Fonts.txt
      Attribution and separate licences for the optional seal faces
      崇羲篆體 (CC BY-ND 3.0 TW) and 全字庫說文解字 EBAS (Open Government
      Data License v1.0).

FilmSim's render engine is an independent C++/Metal implementation of the
spektrafilm model. The film simulation, the measured profiles and the
print+scan model are Andrea Volpato's spektrafilm, and the link above is where
that project lives. FilmSim is not affiliated with or endorsed by spektrafilm's
author.
