---
id: groups-owner-tentative
kind: decision
title: グループの指揮者は 1 人、入れ子はなし、子の完了は 1 行で知らせる
parent: groups-conductor
date: 2026-12-22
decided_by: requester
commitment: tentative
sources: [https://github.com/tapoh22334/claude-tower/issues/239, value/011-groups-conductor/orient.md]
---
セッションの推奨を、本人がまとめて了承した。見てから覆してよい。

> 一つのグループに指揮者は一人。
> 指揮者が立てたセッションは、自動でその指揮者のグループに入る。人が立てるときは、立てるときにグループを指定する(指定しなければどこにも入らない)。
> 子が完了になったら、Tower が指揮者に「この子が終わった」と一行だけ知らせる。中身は指揮者が子の報告(正本の Issue など)を読みに行く。
> グループはプロジェクトをまたいでよい。
> 入れ子(グループを束ねるグループ)は作らない。一段だけ。
> 指揮者を見出しの行に印付きで出す。どこにも入っていないセッションは最後に「グループなし」としてまとめる。
> Tower が持つのは、どのセッションがどのグループか、誰が指揮者か、だけ。
