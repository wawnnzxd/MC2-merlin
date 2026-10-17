#!/bin/sh

source /koolshare/scripts/base.sh
eval $(dbus export merlinclash_)
alias echo_date='echo 【$(date +%Y年%m月%d日\ %X)】:'

LOG_FILE=/tmp/upload/merlinclash_log.txt

echo_date "定时重启Clash进程... " >> $LOG_FILE
# 2026-10-17:动作只放 $1(和开机 V150、natguard 自动拉起走同一路径)。原来写的 `start start`
# 会同时命中 clash_config.sh 末尾的 `case $ACTION` 和 `case $2` 两个 start 分支:apply_mc 跑两遍,
# 第二遍的 set_lock 和防火墙重启带起的 N150 start_nat 互等对方的锁约 5 分钟,超时后再杀一次内核、
# 再重建一轮防火墙;这 5 分钟 nat-start 链卡在 N150,fullcone / N97 硬件加速规则都不在(10-09 起每天 07:00 实锤)。
logger "[软件中心-Magic Catling]: 定时重启 Clash(clash_restart_update.sh)"
/bin/sh /koolshare/scripts/clash_config.sh start
