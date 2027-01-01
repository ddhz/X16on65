----------------------------------------------------------------------------------
-- MiSTer2MEGA65 Framework
--
-- MEGA65 main file that contains the whole machine
--
-- MiSTer2MEGA65 done by sy2002 and MJoergen in 2022 and licensed under GPL v3; changed for the X16 by DavidH in 2026
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.globals.all;
use work.types_pkg.all;
use work.video_modes_pkg.all;

library xpm;
use xpm.vcomponents.all;

entity MEGA65_Core is
generic (
   G_BOARD : string                                         -- Which platform are we running on.
);
port (
   --------------------------------------------------------------------------------------------------------
   -- QNICE Clock Domain
   --------------------------------------------------------------------------------------------------------

   -- Get QNICE clock from the framework: for the vdrives as well as for RAMs and ROMs
   qnice_clk_i             : in  std_logic;
   qnice_rst_i             : in  std_logic;

   -- Video and audio mode control
   qnice_dvi_o             : out std_logic;              -- 0=HDMI (with sound), 1=DVI (no sound)
   qnice_video_mode_o      : out video_mode_type;        -- Defined in video_modes_pkg.vhd
   qnice_osm_cfg_scaling_o : out std_logic_vector(8 downto 0);
   qnice_scandoubler_o     : out std_logic;              -- 0 = no scandoubler, 1 = scandoubler
   qnice_audio_mute_o      : out std_logic;
   qnice_audio_filter_o    : out std_logic;
   qnice_zoom_crop_o       : out std_logic;
   qnice_ascal_mode_o      : out std_logic_vector(1 downto 0);
   qnice_ascal_polyphase_o : out std_logic;
   qnice_ascal_triplebuf_o : out std_logic;
   qnice_retro15kHz_o      : out std_logic;              -- 0 = normal frequency, 1 = retro 15 kHz frequency
   qnice_csync_o           : out std_logic;              -- 0 = normal HS/VS, 1 = Composite Sync  

   -- Flip joystick ports
   qnice_flip_joyports_o   : out std_logic;

   -- On-Screen-Menu selections
   qnice_osm_control_i     : in  std_logic_vector(255 downto 0);

   -- QNICE general purpose register
   qnice_gp_reg_i          : in  std_logic_vector(255 downto 0);

   -- Core-specific devices
   qnice_dev_id_i          : in  std_logic_vector(15 downto 0);
   qnice_dev_addr_i        : in  std_logic_vector(27 downto 0);
   qnice_dev_data_i        : in  std_logic_vector(15 downto 0);
   qnice_dev_data_o        : out std_logic_vector(15 downto 0);
   qnice_dev_ce_i          : in  std_logic;
   qnice_dev_we_i          : in  std_logic;
   qnice_dev_wait_o        : out std_logic;

   --------------------------------------------------------------------------------------------------------
   -- HyperRAM Clock Domain
   --------------------------------------------------------------------------------------------------------

   hr_clk_i                : in  std_logic;
   hr_rst_i                : in  std_logic;
   hr_core_write_o         : out std_logic;
   hr_core_read_o          : out std_logic;
   hr_core_address_o       : out std_logic_vector(31 downto 0);
   hr_core_writedata_o     : out std_logic_vector(15 downto 0);
   hr_core_byteenable_o    : out std_logic_vector( 1 downto 0);
   hr_core_burstcount_o    : out std_logic_vector( 7 downto 0);
   hr_core_readdata_i      : in  std_logic_vector(15 downto 0);
   hr_core_readdatavalid_i : in  std_logic;
   hr_core_waitrequest_i   : in  std_logic;
   hr_high_i               : in  std_logic;  -- Core is too fast
   hr_low_i                : in  std_logic;  -- Core is too slow

   --------------------------------------------------------------------------------------------------------
   -- Video Clock Domain
   --------------------------------------------------------------------------------------------------------

   video_clk_o             : out std_logic;
   video_rst_o             : out std_logic;
   video_ce_o              : out std_logic;
   video_ce_ovl_o          : out std_logic;
   video_red_o             : out std_logic_vector(7 downto 0);
   video_green_o           : out std_logic_vector(7 downto 0);
   video_blue_o            : out std_logic_vector(7 downto 0);
   video_vs_o              : out std_logic;
   video_hs_o              : out std_logic;
   video_hblank_o          : out std_logic;
   video_vblank_o          : out std_logic;

   --------------------------------------------------------------------------------------------------------
   -- Core Clock Domain
   --------------------------------------------------------------------------------------------------------

   clk_i                   : in  std_logic;              -- 100 MHz clock

   -- Share clock and reset with the framework
   main_clk_o              : out std_logic;              -- CORE's 8 MHz clock
   main_rst_o              : out std_logic;              -- CORE's reset, synchronized

   -- M2M's reset manager provides 2 signals:
   --    m2m:   Reset the whole machine: Core and Framework
   --    core:  Only reset the core
   main_reset_m2m_i        : in  std_logic;
   main_reset_core_i       : in  std_logic;

   main_pause_core_i       : in  std_logic;

   -- On-Screen-Menu selections
   main_osm_control_i      : in  std_logic_vector(255 downto 0);

   -- QNICE general purpose register converted to main clock domain
   main_qnice_gp_reg_i     : in  std_logic_vector(255 downto 0);

   -- Audio output (Signed PCM)
   main_audio_left_o       : out signed(15 downto 0);
   main_audio_right_o      : out signed(15 downto 0);

   -- M2M Keyboard interface (incl. power led and drive led)
   main_kb_key_num_i       : in  integer range 0 to 79;  -- cycles through all MEGA65 keys
   main_kb_key_pressed_n_i : in  std_logic;              -- low active: debounced feedback: is kb_key_num_i pressed right now?
   main_power_led_o        : out std_logic;
   main_power_led_col_o    : out std_logic_vector(23 downto 0);
   main_drive_led_o        : out std_logic;
   main_drive_led_col_o    : out std_logic_vector(23 downto 0);

   -- Joysticks and paddles input
   main_joy_1_up_n_i       : in  std_logic;
   main_joy_1_down_n_i     : in  std_logic;
   main_joy_1_left_n_i     : in  std_logic;
   main_joy_1_right_n_i    : in  std_logic;
   main_joy_1_fire_n_i     : in  std_logic;
   main_joy_1_up_n_o       : out std_logic;
   main_joy_1_down_n_o     : out std_logic;
   main_joy_1_left_n_o     : out std_logic;
   main_joy_1_right_n_o    : out std_logic;
   main_joy_1_fire_n_o     : out std_logic;
   main_joy_2_up_n_i       : in  std_logic;
   main_joy_2_down_n_i     : in  std_logic;
   main_joy_2_left_n_i     : in  std_logic;
   main_joy_2_right_n_i    : in  std_logic;
   main_joy_2_fire_n_i     : in  std_logic;
   main_joy_2_up_n_o       : out std_logic;
   main_joy_2_down_n_o     : out std_logic;
   main_joy_2_left_n_o     : out std_logic;
   main_joy_2_right_n_o    : out std_logic;
   main_joy_2_fire_n_o     : out std_logic;

   main_pot1_x_i           : in  std_logic_vector(7 downto 0);
   main_pot1_y_i           : in  std_logic_vector(7 downto 0);
   main_pot2_x_i           : in  std_logic_vector(7 downto 0);
   main_pot2_y_i           : in  std_logic_vector(7 downto 0);
   main_rtc_i              : in  std_logic_vector(64 downto 0);

   -- Rear microSD slot, SPI, video_clk domain (patches/0002; the default is for the top files without the patch: no card)
   sd_cs_n_o               : out std_logic;
   sd_clk_o                : out std_logic;
   sd_mosi_o               : out std_logic;
   sd_miso_i               : in  std_logic := '1';

   -- SDRAM of the boards R4 to R6 (patches/0004; the default is for the top files without the patch). mem_clk domain
   sdram_clk_o             : out std_logic;
   sdram_cke_o             : out std_logic;
   sdram_cs_n_o            : out std_logic;
   sdram_ras_n_o           : out std_logic;
   sdram_cas_n_o           : out std_logic;
   sdram_we_n_o            : out std_logic;
   sdram_ba_o              : out std_logic_vector(1 downto 0);
   sdram_a_o               : out std_logic_vector(12 downto 0);
   sdram_dqm_o             : out std_logic_vector(1 downto 0);    -- 1 = DQMH, 0 = DQML
   sdram_dq_o              : out std_logic_vector(15 downto 0);
   sdram_dq_oe_n_o         : out std_logic_vector(15 downto 0);   -- one per pin, low = drive
   sdram_dq_i              : in  std_logic_vector(15 downto 0) := (others => '0');

   -- CBM-488/IEC serial port
   iec_reset_n_o           : out std_logic;
   iec_atn_n_o             : out std_logic;
   iec_clk_en_o            : out std_logic;
   iec_clk_n_i             : in  std_logic;
   iec_clk_n_o             : out std_logic;
   iec_data_en_o           : out std_logic;
   iec_data_n_i            : in  std_logic;
   iec_data_n_o            : out std_logic;
   iec_srq_en_o            : out std_logic;
   iec_srq_n_i             : in  std_logic;
   iec_srq_n_o             : out std_logic;

   -- C64 Expansion Port (aka Cartridge Port)
   cart_en_o               : out std_logic;  -- Enable port, active high
   cart_phi2_o             : out std_logic;
   cart_dotclock_o         : out std_logic;
   cart_dma_i              : in  std_logic;
   cart_reset_oe_o         : out std_logic;
   cart_reset_i            : in  std_logic;
   cart_reset_o            : out std_logic;
   cart_game_oe_o          : out std_logic;
   cart_game_i             : in  std_logic;
   cart_game_o             : out std_logic;
   cart_exrom_oe_o         : out std_logic;
   cart_exrom_i            : in  std_logic;
   cart_exrom_o            : out std_logic;
   cart_nmi_oe_o           : out std_logic;
   cart_nmi_i              : in  std_logic;
   cart_nmi_o              : out std_logic;
   cart_irq_oe_o           : out std_logic;
   cart_irq_i              : in  std_logic;
   cart_irq_o              : out std_logic;
   cart_roml_oe_o          : out std_logic;
   cart_roml_i             : in  std_logic;
   cart_roml_o             : out std_logic;
   cart_romh_oe_o          : out std_logic;
   cart_romh_i             : in  std_logic;
   cart_romh_o             : out std_logic;
   cart_ctrl_oe_o          : out std_logic; -- 0 : tristate (i.e. input), 1 : output
   cart_ba_i               : in  std_logic;
   cart_rw_i               : in  std_logic;
   cart_io1_i              : in  std_logic;
   cart_io2_i              : in  std_logic;
   cart_ba_o               : out std_logic;
   cart_rw_o               : out std_logic;
   cart_io1_o              : out std_logic;
   cart_io2_o              : out std_logic;
   cart_addr_oe_o          : out std_logic; -- 0 : tristate (i.e. input), 1 : output
   cart_a_i                : in  unsigned(15 downto 0);
   cart_a_o                : out unsigned(15 downto 0);
   cart_data_oe_o          : out std_logic; -- 0 : tristate (i.e. input), 1 : output
   cart_d_i                : in  unsigned( 7 downto 0);
   cart_d_o                : out unsigned( 7 downto 0)
);
end entity MEGA65_Core;

architecture synthesis of MEGA65_Core is

---------------------------------------------------------------------------------------------
-- Clocks and active high reset signals for each clock domain
---------------------------------------------------------------------------------------------

signal main_clk               : std_logic;               -- 8 MHz: the X16's CPU clock
signal main_rst               : std_logic;
signal video_clk              : std_logic;               -- 25 MHz: VERA's pixel clock
signal video_rst              : std_logic;
signal mem_clk                : std_logic;               -- 80 MHz: SDRAM

---------------------------------------------------------------------------------------------
-- On-screen menu: index of the line in config.vhd's OPTM_ITEMS = bit of qnice_osm_control_i and main_osm_control_i.
-- The comment is the line's text: scripts/check-menu.py compares them
---------------------------------------------------------------------------------------------

constant C_MENU_HDMI_16_9_50   : natural := 5;  -- "720p 50 Hz 16:9"
constant C_MENU_HDMI_16_9_60   : natural := 6;  -- "720p 60 Hz 16:9"
constant C_MENU_HDMI_4_3_50    : natural := 7;  -- "576p 50 Hz 4:3"
constant C_MENU_HDMI_5_4_50    : natural := 8;  -- "576p 50 Hz 5:4"
constant C_MENU_HDMI_640_60    : natural := 9;  -- "640x480 60 Hz"
constant C_MENU_HDMI_720_5994  : natural := 10; -- "720x480 59.94 Hz"
constant C_MENU_SVGA_800_60    : natural := 11; -- "800x600 60 Hz"
constant C_MENU_CRT_EMULATION  : natural := 15; -- "HDMI: CRT emulation"
constant C_MENU_SOUND_FILTER   : natural := 16; -- "Sound filter"
constant C_MENU_ALT_LAYER      : natural := 26; -- "ALT: extra X16 keys"
constant C_MENU_JOY_KEYS       : natural := 27; -- "Pad buttons on keys"
constant C_MENU_JOY_SWAP       : natural := 28; -- "Swap joystick ports"
constant C_MENU_RAM_2MB        : natural := 29; -- "2 MB RAM"
constant C_MENU_CPU_65C816     : natural := 33; -- "65C816"
constant C_MENU_CPU_65C02      : natural := 34; -- "65C02"

---------------------------------------------------------------------------------------------
-- qnice_clk
---------------------------------------------------------------------------------------------

signal qnice_rom_we            : std_logic;               -- write strobe of the X16's system ROM
signal qnice_cart_ce           : std_logic;               -- cartridge loader: this device is addressed
signal qnice_cart_data         : std_logic_vector(15 downto 0);
signal qnice_cart_wait         : std_logic;
signal qnice_nvram_ce          : std_logic;               -- settings RAM: this device is addressed
signal qnice_nvram_data        : std_logic_vector(15 downto 0);
signal qnice_nvram_wait        : std_logic;

begin

   hr_core_write_o      <= '0';
   hr_core_read_o       <= '0';
   hr_core_address_o    <= (others => '0');
   hr_core_writedata_o  <= (others => '0');
   hr_core_byteenable_o <= (others => '0');
   hr_core_burstcount_o <= (others => '0');

   -- Tristate all expansion port drivers that we can directly control
   -- @TODO: As soon as we support modules that can act as busmaster, we need to become more flexible here
   cart_ctrl_oe_o       <= '0';
   cart_addr_oe_o       <= '0';
   cart_data_oe_o       <= '0';

   -- Due to a bug in the R5/R6 boards, the cartridge port needs to be enabled for joystick port 2 to work 
   cart_en_o            <= '1';

   cart_reset_oe_o      <= '0';
   cart_game_oe_o       <= '0';
   cart_exrom_oe_o      <= '0';
   cart_nmi_oe_o        <= '0';
   cart_irq_oe_o        <= '0';
   cart_roml_oe_o       <= '0';
   cart_romh_oe_o       <= '0';

   -- Default values for all signals
   cart_phi2_o          <= '0';
   cart_reset_o         <= '1';
   cart_dotclock_o      <= '0';
   cart_game_o          <= '1';
   cart_exrom_o         <= '1';
   cart_nmi_o           <= '1';
   cart_irq_o           <= '1';
   cart_roml_o          <= '0';
   cart_romh_o          <= '0';
   cart_ba_o            <= '0';
   cart_rw_o            <= '0';
   cart_io1_o           <= '0';
   cart_io2_o           <= '0';
   cart_a_o             <= (others => '0');
   cart_d_o             <= (others => '0');

   main_joy_1_up_n_o    <= '1';
   main_joy_1_down_n_o  <= '1';
   main_joy_1_left_n_o  <= '1';
   main_joy_1_right_n_o <= '1';
   main_joy_1_fire_n_o  <= '1';
   main_joy_2_up_n_o    <= '1';
   main_joy_2_down_n_o  <= '1';
   main_joy_2_left_n_o  <= '1';
   main_joy_2_right_n_o <= '1';
   main_joy_2_fire_n_o  <= '1';


   clk_gen : entity work.clk
      port map (
         sys_clk_i         => clk_i,           -- 100 MHz
         cpu_clk_o         => main_clk,        -- 8 MHz
         cpu_rst_o         => main_rst,
         pix_clk_o         => video_clk,       -- 25 MHz
         pix_rst_o         => video_rst,
         mem_clk_o         => mem_clk,         -- 80 MHz
         mem_rst_o         => open             -- the SDRAM controller takes main_rst
      ); -- clk_gen

   main_clk_o  <= main_clk;
   main_rst_o  <= main_rst;
   video_clk_o <= video_clk;
   video_rst_o <= video_rst;

   ---------------------------------------------------------------------------------------------
   -- The X16: main_clk, video_clk, and the ROM's write port in qnice_clk
   ---------------------------------------------------------------------------------------------

   -- MEGA65's power led: By default, it is on and glows green when the MEGA65 is powered on.
   -- We switch it to blue when a long reset is detected and as long as the user keeps pressing the preset button
   main_power_led_o     <= '1';
   main_power_led_col_o <= x"0000FF" when main_reset_m2m_i else x"00FF00";

   i_main : entity work.main
      port map (
         clk_main_i           => main_clk,
         clk_video_i          => video_clk,
         clk_mem_i            => mem_clk,
         mem_reset_i          => main_rst,               -- MMCM not locked, nothing else
         reset_soft_i         => main_reset_core_i,
         reset_hard_i         => main_reset_m2m_i,
         menu_open_i          => main_pause_core_i,      -- OPTM_PAUSE in config.vhd
         joy_keys_i           => main_osm_control_i(C_MENU_JOY_KEYS),
         alt_layer_i          => main_osm_control_i(C_MENU_ALT_LAYER),
         ram_2mb_i            => main_osm_control_i(C_MENU_RAM_2MB),
         cpu_65c02_i          => main_osm_control_i(C_MENU_CPU_65C02),

         -- QNICE sets address, data and strobe after its rising edge: write on the falling edge
         rom_clk_i            => not qnice_clk_i,
         rom_we_i             => qnice_rom_we,
         rom_addr_i           => qnice_dev_addr_i(17 downto 0),
         rom_data_i           => qnice_dev_data_i(7 downto 0),

         -- Cartridge loader, device C_DEV_X16_CART
         clk_qnice_i          => qnice_clk_i,
         reset_qnice_i        => qnice_rst_i,
         cart_ce_i            => qnice_cart_ce,
         cart_we_i            => qnice_dev_we_i,
         cart_addr_i          => qnice_dev_addr_i,
         cart_data_i          => qnice_dev_data_i,
         cart_data_o          => qnice_cart_data,
         cart_wait_o          => qnice_cart_wait,

         -- Settings RAM, device C_DEV_X16_NVRAM
         nvram_ce_i           => qnice_nvram_ce,
         nvram_data_o         => qnice_nvram_data,
         nvram_wait_o         => qnice_nvram_wait,

         -- Video output, video_clk domain: 640x480, 59.5 Hz, one pixel per clock
         video_ce_o           => video_ce_o,
         video_ce_ovl_o       => video_ce_ovl_o,
         video_red_o          => video_red_o,
         video_green_o        => video_green_o,
         video_blue_o         => video_blue_o,
         video_vs_o           => video_vs_o,
         video_hs_o           => video_hs_o,
         video_hblank_o       => video_hblank_o,
         video_vblank_o       => video_vblank_o,

         -- audio output (pcm format, signed values)
         audio_left_o         => main_audio_left_o,
         audio_right_o        => main_audio_right_o,

         drive_led_o          => main_drive_led_o,

         -- M2M Keyboard interface
         kb_key_num_i         => main_kb_key_num_i,
         kb_key_pressed_n_i   => main_kb_key_pressed_n_i,

         -- MEGA65 joysticks and paddles/mouse/potentiometers
         joy_1_up_n_i         => main_joy_1_up_n_i ,
         joy_1_down_n_i       => main_joy_1_down_n_i,
         joy_1_left_n_i       => main_joy_1_left_n_i,
         joy_1_right_n_i      => main_joy_1_right_n_i,
         joy_1_fire_n_i       => main_joy_1_fire_n_i,

         joy_2_up_n_i         => main_joy_2_up_n_i,
         joy_2_down_n_i       => main_joy_2_down_n_i,
         joy_2_left_n_i       => main_joy_2_left_n_i,
         joy_2_right_n_i      => main_joy_2_right_n_i,
         joy_2_fire_n_i       => main_joy_2_fire_n_i,

         pot1_x_i             => main_pot1_x_i,
         pot1_y_i             => main_pot1_y_i,
         pot2_x_i             => main_pot2_x_i,
         pot2_y_i             => main_pot2_y_i,

         rtc_i                => main_rtc_i,

         sd_cs_n_o            => sd_cs_n_o,
         sd_clk_o             => sd_clk_o,
         sd_mosi_o            => sd_mosi_o,
         sd_miso_i            => sd_miso_i,

         sdram_clk_o          => sdram_clk_o,
         sdram_cke_o          => sdram_cke_o,
         sdram_cs_n_o         => sdram_cs_n_o,
         sdram_ras_n_o        => sdram_ras_n_o,
         sdram_cas_n_o        => sdram_cas_n_o,
         sdram_we_n_o         => sdram_we_n_o,
         sdram_ba_o           => sdram_ba_o,
         sdram_a_o            => sdram_a_o,
         sdram_dqm_o          => sdram_dqm_o,
         sdram_dq_o           => sdram_dq_o,
         sdram_dq_oe_n_o      => sdram_dq_oe_n_o,
         sdram_dq_i           => sdram_dq_i
      ); -- i_main

   ---------------------------------------------------------------------------------------------
   -- Audio and video settings (QNICE clock domain)
   ---------------------------------------------------------------------------------------------

   -- Due to a discussion on the MEGA65 discord (https://discord.com/channels/719326990221574164/794775503818588200/1039457688020586507)
   -- we decided to choose a naming convention for the PAL modes that might be more intuitive for the end users than it is
   -- for the programmers: "4:3" means "meant to be run on a 4:3 monitor", "5:4 on a 5:4 monitor".
   -- The technical reality is though, that in our "5:4" mode we are actually doing a 4/3 aspect ratio adjustment
   -- while in the 4:3 mode we are outputting a 5:4 image. This is kind of odd, but it seemed that our 4/3 aspect ratio
   -- adjusted image looks best on a 5:4 monitor and the other way round.
   -- Not sure if this will stay forever or if we will come up with a better naming convention.
   qnice_video_mode_o <= C_VIDEO_SVGA_800_60   when qnice_osm_control_i(C_MENU_SVGA_800_60)    = '1' else
                         C_VIDEO_HDMI_720_5994 when qnice_osm_control_i(C_MENU_HDMI_720_5994)  = '1' else
                         C_VIDEO_HDMI_640_60   when qnice_osm_control_i(C_MENU_HDMI_640_60)    = '1' else
                         C_VIDEO_HDMI_5_4_50   when qnice_osm_control_i(C_MENU_HDMI_5_4_50)    = '1' else
                         C_VIDEO_HDMI_4_3_50   when qnice_osm_control_i(C_MENU_HDMI_4_3_50)    = '1' else
                         C_VIDEO_HDMI_16_9_60  when qnice_osm_control_i(C_MENU_HDMI_16_9_60)   = '1' else
                         C_VIDEO_HDMI_16_9_50;

   -- Use On-Screen-Menu selections to configure several audio and video settings
   -- Video and audio mode control
   qnice_dvi_o                <= '0';                                         -- 0=HDMI (with sound), 1=DVI (no sound)
   qnice_scandoubler_o        <= '0';                                         -- VERA's picture is already 31 kHz
   qnice_audio_mute_o         <= '0';                                         -- audio is not muted
   qnice_audio_filter_o       <= qnice_osm_control_i(C_MENU_SOUND_FILTER);    -- MiSTer's filter, on by default; constants in globals.vhd
   qnice_zoom_crop_o          <= '0';                                         -- M2M's crop.vhd knows only the C64's borders
   
   -- These two signals are often used as a pair (i.e. both '1'), particularly when
   -- you want to run old analog cathode ray tube monitors or TVs (via SCART)
   -- If you want to provide your users a choice, then a good choice is:
   --    "Standard VGA":                     qnice_retro15kHz_o=0 and qnice_csync_o=0
   --    "Retro 15 kHz with HSync and VSync" qnice_retro15kHz_o=1 and qnice_csync_o=0
   --    "Retro 15 kHz with CSync"           qnice_retro15kHz_o=1 and qnice_csync_o=1
   qnice_retro15kHz_o         <= '0';
   qnice_csync_o              <= '0';
   qnice_osm_cfg_scaling_o    <= (others => '1');

   -- ascal filters that are applied while processing the input
   -- 00 : Nearest Neighbour
   -- 01 : Bilinear
   -- 10 : Sharp Bilinear
   -- 11 : Bicubic
   qnice_ascal_mode_o         <= "00";

   -- If polyphase is '1' then the ascal filter mode is ignored and polyphase filters are used instead
   -- @TODO: Right now, the filters are hardcoded in the M2M framework, we need to make them changeable inside m2m-rom.asm
   qnice_ascal_polyphase_o    <= qnice_osm_control_i(C_MENU_CRT_EMULATION);

   -- ascal triple-buffering
   -- @TODO: Right now, the M2M framework only supports OFF, so do not touch until the framework is upgraded
   qnice_ascal_triplebuf_o    <= '0';

   -- Flip joystick ports (i.e. the joystick in port 2 is used as joystick 1 and vice versa)
   -- M2M swaps the paddle lines too
   qnice_flip_joyports_o      <= qnice_osm_control_i(C_MENU_JOY_SWAP);

   ---------------------------------------------------------------------------------------------
   -- Core specific device handling (QNICE clock domain)
   ---------------------------------------------------------------------------------------------

   core_specific_devices : process(all)
   begin
      -- make sure that this is x"EEEE" by default and avoid a register here by having this default value
      qnice_dev_data_o     <= x"EEEE";
      qnice_dev_wait_o     <= '0';

      qnice_rom_we         <= '0';
      qnice_cart_ce        <= '0';
      qnice_nvram_ce       <= '0';

      case qnice_dev_id_i is

         -- X16 system ROM, 256 KB, write only: M2M loads /X16/rom.bin before it releases the X16's reset
         -- (globals.vhd, C_CRTROMS_AUTO). One byte per address. Bytes after the first 256 KB are ignored.
         when C_DEV_X16_ROM =>
            if unsigned(qnice_dev_addr_i(27 downto 18)) = 0 then
               qnice_rom_we      <= qnice_dev_ce_i and qnice_dev_we_i;
            end if;

         -- Cartridge files, menu line "Cartridge:%s" (globals.vhd, C_CRTROMS_MAN). Every address: the loader counts the bytes itself,
         -- and its control registers are in window $FFFF. It makes QNICE wait until a byte is in the SDRAM
         when C_DEV_X16_CART =>
            qnice_cart_ce        <= qnice_dev_ce_i;
            qnice_dev_data_o     <= qnice_cart_data;
            qnice_dev_wait_o     <= qnice_cart_wait;

         -- The X16's settings RAM: loaded from /X16/x16nvram like the ROM, saved by X16_NVRAM in m2m-rom.asm
         when C_DEV_X16_NVRAM =>
            qnice_nvram_ce       <= qnice_dev_ce_i;
            qnice_dev_data_o     <= qnice_nvram_data;
            qnice_dev_wait_o     <= qnice_nvram_wait;

         when others => null;
      end case;
   end process core_specific_devices;

   -- Drive led: the X16's activity LED (main.vhd). No virtual drives (globals.vhd, C_VDNUM = 0).
   main_drive_led_col_o <= x"00FF00";  -- 24-bit RGB value for the led

end architecture synthesis;
