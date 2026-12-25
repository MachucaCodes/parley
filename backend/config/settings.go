package config

import (
	"fmt"
	"os"
	"os/user"

	"github.com/adrg/xdg"
	"gopkg.in/ini.v1"
)

var configFilePath string
var cfg *ini.File

type IniFile struct {
	*General
	*Keymap
	*Ui
	*Colors
}

type General struct {
	DownloadPath         string
	PreviewPath          string
	CmdPrefix            string
	ShowCommand          string
	EnableNotifications  bool
	UseTerminalBell      bool
	NotificationTimeout  int64
	BacklogMsgQuantity   int
	EnableTranslation    bool
	TranslationModelPath string
	TranslationDialect   string
}

type Keymap struct {
	SwitchPanels    string
	FocusMessages   string
	FocusInput      string
	FocusChats      string
	Copyuser        string
	Pasteuser       string
	CommandBacklog  string
	CommandRead     string
	CommandUnread   string
	CommandConnect  string
	CommandQuit     string
	CommandHelp     string
	SearchChats     string
	JumpUnread      string
	MessageDownload string
	MessageOpen     string
	MessageShow     string
	MessageUrl      string
	MessageInfo     string
	MessageRevoke   string
}

type Ui struct {
	ChatSidebarWidth int
}

type Colors struct {
	Background      string
	Text            string
	ForwardedText   string
	ListHeader      string
	ListContact     string
	ListGroup       string
	ChatContact     string
	ChatMe          string
	Borders         string
	InputBackground string
	InputText       string
	UnreadCount     string
	Positive        string
	Negative        string
	TranslationText string
}

var Config = IniFile{
	&General{
		DownloadPath:         GetHomeDir() + "Downloads",
		PreviewPath:          GetHomeDir() + "Downloads",
		CmdPrefix:            "/",
		ShowCommand:          "chafa --format=symbols --colors=full",
		EnableNotifications:  false,
		UseTerminalBell:      false,
		NotificationTimeout:  60,
		BacklogMsgQuantity:   10,
		EnableTranslation:    true,
		TranslationModelPath: "",
		TranslationDialect:   "es-CR",
	},
	&Keymap{
		SwitchPanels:    "Tab",
		FocusMessages:   "Ctrl+w",
		FocusInput:      "Ctrl+Space",
		FocusChats:      "Ctrl+e",
		CommandBacklog:  "Ctrl+b",
		CommandRead:     "Ctrl+n",
		CommandUnread:   "Ctrl+u",
		Copyuser:        "Ctrl+c",
		Pasteuser:       "Ctrl+v",
		CommandConnect:  "Ctrl+r",
		CommandQuit:     "Ctrl+q",
		CommandHelp:     "Ctrl+?",
		SearchChats:     "Ctrl+f",
		JumpUnread:      "Ctrl+j",
		MessageDownload: "d",
		MessageInfo:     "i",
		MessageOpen:     "o",
		MessageUrl:      "u",
		MessageRevoke:   "r",
		MessageShow:     "s",
	},
	&Ui{
		ChatSidebarWidth: 30,
	},
	&Colors{
		Background:      "black",
		Text:            "white",
		ForwardedText:   "purple",
		ListHeader:      "yellow",
		ListContact:     "green",
		ListGroup:       "blue",
		ChatContact:     "green",
		ChatMe:          "blue",
		Borders:         "white",
		InputBackground: "blue",
		InputText:       "white",
		UnreadCount:     "yellow",
		Positive:        "green",
		Negative:        "red",
		TranslationText: "silver",
	},
}

func InitConfig() {
	MigrateLegacyPaths()
	var err error
	if configFilePath, err = xdg.ConfigFile("parley/parley.config"); err == nil {
		// add any new values
		var cfg *ini.File
		if cfg, err = ini.Load(configFilePath); err == nil {
			cfg.NameMapper = ini.TitleUnderscore
			cfg.ValueMapper = os.ExpandEnv
			if section, err := cfg.GetSection("general"); err == nil {
				section.MapTo(&Config.General)
			}
			if section, err := cfg.GetSection("keymap"); err == nil {
				section.MapTo(&Config.Keymap)
			}
			if section, err := cfg.GetSection("ui"); err == nil {
				section.MapTo(&Config.Ui)
			}
			if section, err := cfg.GetSection("colors"); err == nil {
				section.MapTo(&Config.Colors)
			}
			//TODO: only save if changes
			//newCfg := ini.Empty()
			//if err = ini.ReflectFromWithMapper(newCfg, &Config, ini.TitleUnderscore); err == nil {
			//err = newCfg.SaveTo(configFilePath)
			//}
		} else {
			cfg = ini.Empty()
			cfg.NameMapper = ini.TitleUnderscore
			cfg.ValueMapper = os.ExpandEnv
			if err = ini.ReflectFromWithMapper(cfg, &Config, ini.TitleUnderscore); err == nil {
				err = cfg.SaveTo(configFilePath)
			}
		}
	}
	if err != nil {
		fmt.Print(err.Error())
	}
}

func GetConfigFilePath() string {
	return configFilePath
}

func GetSessionFilePath() string {
	if sessionFilePath, err := xdg.ConfigFile("parley/session"); err == nil {
		return sessionFilePath
	}
	return GetHomeDir() + ".parley.session"
}

func GetChatCacheFilePath() string {
	if cachePath, err := xdg.ConfigFile("parley/chatcache.json"); err == nil {
		return cachePath
	}
	return GetHomeDir() + ".parley.chatcache.json"
}

func GetMessageCacheFilePath() string {
	if cachePath, err := xdg.ConfigFile("parley/messages.json"); err == nil {
		return cachePath
	}
	return GetHomeDir() + ".parley.messages.json"
}

func GetTranslationCacheFilePath() string {
	if cachePath, err := xdg.ConfigFile("parley/translations.json"); err == nil {
		return cachePath
	}
	return GetHomeDir() + ".parley.translations.json"
}

func GetTranscriptionCacheFilePath() string {
	if cachePath, err := xdg.ConfigFile("parley/transcriptions.json"); err == nil {
		return cachePath
	}
	return GetHomeDir() + ".parley.transcriptions.json"
}

func GetImageCacheFilePath() string {
	if cachePath, err := xdg.ConfigFile("parley/imagecache.json"); err == nil {
		return cachePath
	}
	return GetHomeDir() + ".parley.imagecache.json"
}

// gets the OS home dir with a path separator at the end
func GetHomeDir() string {
	usr, err := user.Current()
	if err != nil {
	}
	return usr.HomeDir + string(os.PathSeparator)
}
