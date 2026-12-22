---
id: group-view-derived-from-project-order
kind: decision
title: グループ単位の並びは保存せず、プロジェクト単位の並びから毎回導く
parent: groups-conductor-build
scope: design
date: 2026-12-22
decided_by: session
reversibility: easy
sources: [value/011-groups-conductor/harness.md]
---
一覧の cache と背景の作り直しは、プロジェクト単位の並びだけを扱う。グループ単位の並びは、読み込んだ配列と所属のファイルから、fork せずに導く。

捨てた案は、並べ方ごとに cache を持つ案である。切り替えに作り直しの数秒がかかり、楽観的な編集を 2 つの並びで正しく保つ必要が生じるため採らない。後から「なぜ cache に入れないのか」と問われる見込みがあるため記録する。
