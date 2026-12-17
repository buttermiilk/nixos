#pragma once

#include <X11/XF86keysym.h>

/* appearance */
static const unsigned int borderpx = 3;
static const unsigned int snap     = 0;
static const int showbar           = 1;
static const int topbar            = 1;
static const int user_bh           = 30;

static const char *fonts[] = {
	"FantasqueSansM Nerd Font:size=11",
	"Iosevka Nerd Font Propo:size=12",
	"Noto Sans CJK SC:size=11",
};

#define COORDINATES_STYLE "󰆾 %d,%d"
#define COORDINATES_DIVISOR 10
#define MOVE_CANVAS_STEP 120

static MAYBE_CONST char normbgcolor[]     = "#1f1f1f";
static MAYBE_CONST char normbordercolor[] = "#373b41";
static MAYBE_CONST char normfgcolor[]     = "#d8dee9";
static MAYBE_CONST char selfgcolor[]      = "#ffffff";
static MAYBE_CONST char selbordercolor[]  = "#6f8fa8";
static MAYBE_CONST char selbgcolor[]      = "#6f8fa8";
static MAYBE_CONST char *colors[][3] = {
	/*               fg           bg           border   */
	[SchemeNorm] = { normfgcolor, normbgcolor, normbordercolor },
	[SchemeSel]  = { selfgcolor,  selbgcolor,  selbordercolor  },
};

#define CENTER_NEW_FLOATING_WINDOWS 0
#define NEW_FLOATING_WINDOWS_APPEAR_UNDER_CURSOR 0
#define BAR_ALWAYS_ON_TOP 1
#define PINNED_WINDOWS_ALWAYS_ON_TOP 1

/* 3 infinite-canvas tags */
static const char *tags[]         = { "1", "2", "3" };
static const char *occupiedtags[] = { "1·", "2·", "3·" };

static const Rule rules[] = {
	/* class          instance  title  tags mask  isfloating  monitor */
	{ "flameshot",    NULL,     NULL,  0,         1,          -1 },
	{ "Pavucontrol",  NULL,     NULL,  0,         1,          -1 },
};

/* layouts: floating first (default) */
static const float mfact        = 0.55;
static const int nmaster        = 1;
static const int resizehints    = 1;
static const int lockfullscreen = 1;
static const int refreshrate    = 240;

static const Layout layouts[] = {
	/* symbol   arrange function */
	{ "><>",    NULL },    /* floating infinite canvas (default) */
	{ "[]=",    tile },
	{ "[M]",    monocle },
};

/* key definitions */
#define MODKEY Mod4Mask

#define TAGKEYS(KEY, TAG) \
	{ MODKEY,           KEY, view, {.ui = 1 << TAG} }, \
	{ MODKEY|ShiftMask, KEY, tag,  {.ui = 1 << TAG} },

#define SHCMD(cmd) { .v = (const char*[]){ "/bin/sh", "-c", cmd, NULL } }

/* commands */
static char dmenumon[2] = "0"; /* required by vxwm's spawn() */
static const char *dmenucmd[]        = { "rofi", "-show", "drun", NULL };
static const char *termcmd[]         = { "kitty", NULL };
static const char *rofiwincmd[]      = { "rofi", "-show", "window", NULL };
static const char *powermenucmd[]    = { "powermenu", NULL };
static const char *lockcmd[]         = { "/run/wrappers/bin/physlock", NULL };
static const char *screenshotcmd[]   = { "flameshot", "gui", NULL };
static const char *clickercmd[]      = { "inhibit-clicker", "toggle", NULL };
static const char *ecocmd[]          = { "eco-mode", "toggle", NULL };
static const char *perfcmd[]         = { "performance-mode", "toggle", NULL };
static const char *restartcmd[]      = { "vxwm-restart", NULL };
static const char *pavucontrolcmd[]  = { "pavucontrol", NULL };

static const char *brightdowncmd[]   = { "brightnessctl", "set", "10%-", NULL };
static const char *brightupcmd[]     = { "brightnessctl", "set", "+10%", NULL };
static const char *micmutecmd[]      = { "pactl", "set-source-mute", "@DEFAULT_SOURCE@", "toggle", NULL };

static const Key keys[] = {
	/* modifier                   key                       function                argument */
	/* launchers & apps */
	{ MODKEY,                     XK_Return,                spawn,                  {.v = termcmd } },
	{ MODKEY,                     XK_d,                     spawn,                  {.v = dmenucmd } },
	{ MODKEY,                     XK_Tab,                   spawn,                  {.v = rofiwincmd } },
	{ MODKEY,                     XK_p,                     spawn,                  {.v = powermenucmd } },
	{ MODKEY|ShiftMask,           XK_x,                     spawn,                  {.v = lockcmd } },
	{ 0,                          XK_Print,                 spawn,                  {.v = screenshotcmd } },
	{ MODKEY|ShiftMask,           XK_s,                     spawn,                  {.v = screenshotcmd } },
	{ MODKEY|Mod1Mask,            XK_x,                     spawn,                  {.v = clickercmd } },
	{ MODKEY,                     XK_b,                     spawn,                  {.v = ecocmd } },
	{ MODKEY|ShiftMask,           XK_b,                     spawn,                  {.v = perfcmd } },

	/* media & brightness */
	{ 0,                          XF86XK_AudioMute,         spawn,                  SHCMD("pactl set-sink-mute @DEFAULT_SINK@ toggle && pkill -USR1 -x vxwm-status || true") },
	{ 0,                          XF86XK_AudioLowerVolume,  spawn,                  SHCMD("pactl set-sink-volume @DEFAULT_SINK@ -5% && pkill -USR1 -x vxwm-status || true") },
	{ 0,                          XF86XK_AudioRaiseVolume,  spawn,                  SHCMD("pactl set-sink-volume @DEFAULT_SINK@ +5% && pkill -USR1 -x vxwm-status || true") },
	{ 0,                          XF86XK_AudioMicMute,      spawn,                  {.v = micmutecmd } },
	{ 0,                          XF86XK_MonBrightnessDown, spawn,                  {.v = brightdowncmd } },
	{ 0,                          XF86XK_MonBrightnessUp,   spawn,                  {.v = brightupcmd } },

	/* window management */
	{ MODKEY,                     XK_q,                     killclient,             {0} },
	{ MODKEY,                     XK_f,                     enhancedtogglefloating, {0} },
	{ MODKEY|ControlMask,         XK_r,                     spawn,                  {.v = restartcmd } },

	/* infinite canvas */
	{ MODKEY,                     XK_r,                     homecanvas,             {0} },
	{ MODKEY|ShiftMask,           XK_r,                     centerwindow,           {0} },

	/* tags 1..3 */
	TAGKEYS(                      XK_1,                     0)
	TAGKEYS(                      XK_2,                     1)
	TAGKEYS(                      XK_3,                     2)
};

/* mouse button definitions */
static const Button buttons[] = {
	/* click          event mask  button   function          argument */
	/* pan infinite canvas: Super+MiddleDrag anywhere, or plain LeftDrag on wallpaper */
	{ ClkRootWin,     MODKEY,     Button2, movecanvasmouse,  {.f = 1.0 } },
	{ ClkClientWin,   MODKEY,     Button2, movecanvasmouse,  {.f = 1.0 } },
	{ ClkRootWin,     0,          Button1, movecanvasmouse,  {.f = 1.0 } },

	/* move & 8-sided resize windows */
	{ ClkClientWin,   MODKEY,     Button1, movemouse,        {0} },
	{ ClkClientWin,   MODKEY,     Button3, resizemouse,      {0} },

	/* bar clicks */
	{ ClkTagBar,      0,          Button1, view,             {0} },
	{ ClkStatusText,  0,          Button1, spawn,            {.v = pavucontrolcmd } },
	{ ClkStatusText,  0,          Button3, spawn,            {.v = powermenucmd } },
};
