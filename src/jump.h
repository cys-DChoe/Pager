// 앱 창이 다른 데스크탑에 있으면 그 데스크탑으로 넘김.
// Mission Slider 가 켜져 있으면 직접 부탁하고(권한 필요 없음), 없으면 Ctrl+숫자를 누름
#pragma once
#import <Foundation/Foundation.h>

// pid 앱의 창이 있는 데스크탑 번호(1~10). 지금 데스크탑에 있거나, 창이 없거나, 번호로 갈 수 없는 곳(전체 화면·다른 모니터)이면 0.
// space 에는 그 데스크탑의 ID 를 담음
int jump_desktop_of(pid_t pid, uint64_t *space);
// Ctrl+숫자를 보내고 그 데스크탑에 닿을 때까지 기다림 (최대 1초). 닿았으면 걸린 ms, 아니면 -1. 메인 스레드에서 부르지 말 것
double jump_go(int desktop, uint64_t space);

// Mission Slider 에 부탁함. YES 면 답을 받음: space 가 0 이면 넘길 필요 없음(또는 못 감), 아니면 그 데스크탑으로 넘기기 시작함.
// NO 면 Mission Slider 가 없거나(옛 버전 포함) 잠시 꺼짐. 메인 스레드에서 부르지 말 것
BOOL jump_ask_slider(pid_t pid, uint64_t *space);
// 그 데스크탑에 닿을 때까지 기다림 (최대 1초). 걸린 ms, 못 닿으면 -1
double jump_wait(uint64_t space);
