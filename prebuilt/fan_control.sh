#!/bin/sh
# /sbin/fan_control.sh
# SoC fan controller for RPi5 (QNX). Drives /dev/fan from the SoC
# temperature (millidegrees via `mbox-bcm temperature | awk '{print $2}'`).
#
# Thresholds (millidegrees):
#   < 45000 (45°C)  -> OFF
#   < 55000 (55°C)  -> LOW  (30%)
#   < 65000 (65°C)  -> MID  (60%)
#   >= 65000        -> HIGH (100%)
#
# Safety: a bad/unparseable temperature reading must NEVER drive the fan to
# OFF (0%). Such readings are skipped and the current fan speed is kept.
# This matters because the VC mailbox intermittently returns 0 / error
# readings (e.g. after the fan has been off and the SoC is hot).

export PATH=$PATH:/tmp
# 配置参数
TEMP_LOW=45000      # 45°C以下关闭风扇
TEMP_MID=55000      # 55°C低速
TEMP_HIGH=65000     # 65°C中速
TEMP_MAX=75000      # 75°C全速

SPEED_OFF=0
SPEED_LOW=30
SPEED_MID=60
SPEED_HIGH=100

POLL_INTERVAL=5     # 5秒检查一次

# 设置风扇速度
set_fan_speed() {
    local speed=$1
    local pwm_value

    # 限制范围
    [ $speed -lt 0 ] && speed=0
    [ $speed -gt 100 ] && speed=100

    # 计算PWM值 (0-255)
    pwm_value=$((speed * 255 / 100))

    # 写入 /dev/fan
    echo $pwm_value > /dev/fan 2>/dev/null || echo "Error: Failed to set fan speed"

    echo "Fan speed set to ${speed}% (pwm value: $pwm_value)"
}

# 根据温度计算风扇速度
calc_fan_speed() {
    local temp=$1

    if [ $temp -lt $TEMP_LOW ]; then
        echo $SPEED_OFF
    elif [ $temp -lt $TEMP_MID ]; then
        echo $SPEED_LOW
    elif [ $temp -lt $TEMP_HIGH ]; then
        echo $SPEED_MID
    else
        echo $SPEED_HIGH
    fi
}

# 读取温度（millidegrees）。失败时返回空。
read_temperature() {
    local temp
    temp=$(mbox-bcm temperature 2>/dev/null | awk '{print $2}')
    echo "$temp"
}

# 检查温度是否有效：非空、纯数字、且在合理范围内。
# 返回 0 = 有效，非 0 = 无效。
valid_temp() {
    local t="$1"
    # 必须为纯数字（空或非数字直接判无效）。
    # 注意：QNX /bin/sh 不支持 [^0-9] 取反（当成 {^,0-9} 字面类），
    # 需用 POSIX 的 [!0-9] 表示"非数字"。
    case "$t" in
        ''|*[!0-9]*)
            return 1
            ;;
    esac
    # 范围：100..99990 (0.10..99.99°C)
    [ "$t" -lt 100 ] && return 1
    [ "$t" -ge 99990 ] && return 1
    return 0
}

# 清理退出
cleanup() {
    echo "Shutting down fan controller..."
    set_fan_speed 0
    exit 0
}

# 捕获退出信号
trap cleanup INT TERM

# 主程序
echo "=== BCM2712 Fan Controller ==="
# 重定向输出到日志文件
exec >> /tmp/fan.log 2>&1

echo "Thresholds: OFF<45°C, LOW<55°C, MID<65°C, HIGH>=65°C"

# 等待 /dev/fan 设备就绪
echo "Waiting for /dev/fan device..."
while ! [ -e /dev/fan ]; do
    sleep 1
done
echo "/dev/fan device is ready"

current_speed=-1

# 主循环
while true; do
    # 读取温度
    temp=$(read_temperature)

    # 验证温度；无效则保留当前风扇速度（避免坏读数把风扇关到 0%）
    if ! valid_temp "$temp"; then
        echo "$(date '+%H:%M:%S') - Bad temp '$temp', keeping current fan speed"
        sleep $POLL_INTERVAL
        continue
    fi

    # 计算目标速度
    target_speed=$(calc_fan_speed $temp)

    # 只在速度改变时调整
    if [ "$target_speed" != "$current_speed" ]; then
        set_fan_speed $target_speed
        current_speed=$target_speed

        # 转换温度显示
        temp_c=$((temp / 1000))
        temp_frac=$(( (temp % 1000) / 100 ))
        echo "$(date '+%Y-%m-%d %H:%M:%S') - Temp: ${temp_c}.${temp_frac}°C -> Fan: ${target_speed}%"
    fi

    sleep $POLL_INTERVAL
done
