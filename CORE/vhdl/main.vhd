----------------------------------------------------------------------------------
-- Commander X16 for MEGA65
--
-- The X16 between M2M's signals: machine, reset sequence, keyboard, joysticks, mouse, clock, picture, sound.
--
-- Based on the MiSTer2MEGA65 template by sy2002 and MJoergen (2022, GPL v3). Unlike in the
-- template this entity has two clocks: clk_main_i (CPU, 8 MHz) and clk_video_i (VERA, 25 MHz), and
-- the ROM's write port in QNICE's clock domain. Crossings: constraints in CORE/CORE.xdc.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity main is
   port (
      clk_main_i              : in  std_logic;                       -- 8 MHz
      clk_video_i             : in  std_logic;                       -- 25 MHz
      clk_mem_i               : in  std_logic;                       -- 80 MHz, edges aligned with clk_main_i, same MMCM

      -- "MMCM not locked", clk_main domain: the SDRAM controller's only reset. An X16 reset must not stop its refresh
      mem_reset_i             : in  std_logic;

      -- M2M's resets, clk_main domain. Any of them resets the whole X16 (x16_reset.vhd)
      reset_soft_i            : in  std_logic;
      reset_hard_i            : in  std_logic;

      -- M2M's menu is open, clk_main domain. The X16 goes on running, only the joysticks are released
      menu_open_i             : in  std_logic;

      -- Menu item: keys press joystick 1's buttons, clk_main domain
      joy_keys_i              : in  std_logic;

      -- Menu item: ALT with another key gives the X16's extra keys, clk_main domain
      alt_layer_i             : in  std_logic;

      -- Menu item: 2 MB of RAM instead of 512 KB, clk_main domain. Taken over while the X16 is in reset
      ram_2mb_i               : in  std_logic;

      -- Menu item: 65C02 instead of the 65C816, clk_main domain. Taken over while the X16 is in reset
      cpu_65c02_i             : in  std_logic;


      -- System ROM, write only, 256 KB. Written on the rising edge of rom_clk_i, X16 in reset
      rom_clk_i               : in  std_logic;
      rom_we_i                : in  std_logic;
      rom_addr_i              : in  std_logic_vector(17 downto 0);
      rom_data_i              : in  std_logic_vector(7 downto 0);

      -- Cartridge files from M2M's firmware: a QNICE device (cart_loader.vhd), clk_qnice domain
      clk_qnice_i             : in  std_logic;
      reset_qnice_i           : in  std_logic;
      cart_ce_i               : in  std_logic;
      cart_we_i               : in  std_logic;
      cart_addr_i             : in  std_logic_vector(27 downto 0);
      cart_data_i             : in  std_logic_vector(15 downto 0);
      cart_data_o             : out std_logic_vector(15 downto 0);
      cart_wait_o             : out std_logic;

      -- Settings RAM: another QNICE device (nvram.vhd), clk_qnice domain. Address, data and write strobe are the cartridge loader's
      nvram_ce_i              : in  std_logic;
      nvram_data_o            : out std_logic_vector(15 downto 0);
      nvram_wait_o            : out std_logic;

      -- Video output, clk_video domain
      video_ce_o              : out std_logic;
      video_ce_ovl_o          : out std_logic;
      video_red_o             : out std_logic_vector(7 downto 0);
      video_green_o           : out std_logic_vector(7 downto 0);
      video_blue_o            : out std_logic_vector(7 downto 0);
      video_vs_o              : out std_logic;
      video_hs_o              : out std_logic;
      video_hblank_o          : out std_logic;
      video_vblank_o          : out std_logic;

      -- Audio output (Signed PCM), clk_main domain
      audio_left_o            : out signed(15 downto 0);
      audio_right_o           : out signed(15 downto 0);

      -- The X16's activity LED, clk_main domain
      drive_led_o             : out std_logic;

      -- M2M Keyboard interface
      kb_key_num_i            : in  integer range 0 to 79;    -- cycles through all MEGA65 keys
      kb_key_pressed_n_i      : in  std_logic;                -- low active: debounced feedback: is kb_key_num_i pressed right now?

      -- MEGA65 joysticks and paddle lines, also a 1351 mouse
      joy_1_up_n_i            : in  std_logic;
      joy_1_down_n_i          : in  std_logic;
      joy_1_left_n_i          : in  std_logic;
      joy_1_right_n_i         : in  std_logic;
      joy_1_fire_n_i          : in  std_logic;

      joy_2_up_n_i            : in  std_logic;
      joy_2_down_n_i          : in  std_logic;
      joy_2_left_n_i          : in  std_logic;
      joy_2_right_n_i         : in  std_logic;
      joy_2_fire_n_i          : in  std_logic;

      pot1_x_i                : in  std_logic_vector(7 downto 0);
      pot1_y_i                : in  std_logic_vector(7 downto 0);
      pot2_x_i                : in  std_logic_vector(7 downto 0);
      pot2_y_i                : in  std_logic_vector(7 downto 0);

      -- The MEGA65's clock, clk_main domain; the bits of one change may arrive one clock apart (x16_rtc.sv)
      rtc_i                   : in  std_logic_vector(64 downto 0);

      -- The X16's SD card, rear microSD slot: SPI mode 0, clk_video domain. Straight from and to VERA's flops,
      -- without a synchroniser: timing and constraints in CORE/CORE.xdc
      sd_cs_n_o               : out std_logic;
      sd_clk_o                : out std_logic;
      sd_mosi_o               : out std_logic;
      sd_miso_i               : in  std_logic;

      -- SDRAM, clk_mem domain, straight from and to the pins' registers (x16_sdram.sv; CORE/CORE.xdc)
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
      sdram_dq_i              : in  std_logic_vector(15 downto 0)
   );
end entity main;

architecture synthesis of main is

   -- CORE/rtl/x16_machine.sv
   component x16_machine is
      port (
         cpu_clk           : in  std_logic;
         cpu_reset_n       : in  std_logic;
         pix_clk           : in  std_logic;
         pix_reset_n       : in  std_logic;
         ram_2mb           : in  std_logic;
         cpu_65c02         : in  std_logic;
         mem_clk           : in  std_logic;
         sdram_rst         : in  std_logic;
         sdram_init_done   : out std_logic;
         sdram_clk         : out std_logic;
         sdram_cke         : out std_logic;
         sdram_cs_n        : out std_logic;
         sdram_ras_n       : out std_logic;
         sdram_cas_n       : out std_logic;
         sdram_we_n        : out std_logic;
         sdram_ba          : out std_logic_vector(1 downto 0);
         sdram_a           : out std_logic_vector(12 downto 0);
         sdram_dqm         : out std_logic_vector(1 downto 0);
         sdram_dq_o        : out std_logic_vector(15 downto 0);
         sdram_dq_oe_n     : out std_logic_vector(15 downto 0);
         sdram_dq_i        : in  std_logic_vector(15 downto 0);
         cart_tab_we       : in  std_logic;
         cart_tab_bank     : in  std_logic_vector(7 downto 0);
         cart_tab_data     : in  std_logic_vector(1 downto 0);
         cart_ld_req       : in  std_logic;
         cart_ld_addr      : in  std_logic_vector(22 downto 0);
         cart_ld_data      : in  std_logic_vector(7 downto 0);
         cart_ld_ack       : out std_logic;
         rom_wr_clk        : in  std_logic;
         rom_wr_en         : in  std_logic;
         rom_wr_addr       : in  std_logic_vector(17 downto 0);
         rom_wr_data       : in  std_logic_vector(7 downto 0);
         smc_reset_req     : out std_logic;
         smc_power_off_req : out std_logic;
         smc_act_led       : out std_logic_vector(7 downto 0);
         ps2_key           : in  std_logic_vector(10 downto 0);
         kbd_queue_count   : out std_logic_vector(4 downto 0);
         nmi_req           : in  std_logic;
         ps2_mouse         : in  std_logic_vector(24 downto 0);
         ps2_mouse_wheel   : in  std_logic_vector(7 downto 0);
         joy1              : in  std_logic_vector(11 downto 0);
         joy2              : in  std_logic_vector(11 downto 0);
         rtc               : in  std_logic_vector(64 downto 0);
         nv_we             : in  std_logic;
         nv_addr           : in  std_logic_vector(6 downto 0);
         nv_wdata          : in  std_logic_vector(7 downto 0);
         nv_rdata          : out std_logic_vector(7 downto 0);
         nv_x16_we         : out std_logic;
         vga_r             : out std_logic_vector(3 downto 0);
         vga_g             : out std_logic_vector(3 downto 0);
         vga_b             : out std_logic_vector(3 downto 0);
         vga_hs_n          : out std_logic;
         vga_vs_n          : out std_logic;
         vga_de            : out std_logic;
         sd_cs_n           : out std_logic;
         sd_sck            : out std_logic;
         sd_mosi           : out std_logic;
         sd_miso           : in  std_logic;
         audio_l           : out std_logic_vector(15 downto 0);
         audio_r           : out std_logic_vector(15 downto 0)
      );
   end component x16_machine;

   signal cpu_reset_n       : std_logic;
   signal pix_reset_n       : std_logic;
   signal smc_reset_req     : std_logic;
   signal smc_power_off_req : std_logic;
   signal smc_act_led       : std_logic_vector(7 downto 0);
   signal reset_req         : std_logic;                       -- from the SMC or the keyboard
   signal sdram_init_done   : std_logic;
   signal ram_wait          : std_logic;                       -- the SDRAM is needed and not ready yet

   -- cartridge loader, clk_main domain
   signal cart_hold         : std_logic;                       -- X16 in reset while a file is loaded
   signal cart_tab_we       : std_logic;
   signal cart_tab_bank     : std_logic_vector(7 downto 0);
   signal cart_tab_data     : std_logic_vector(1 downto 0);
   signal cart_ld_req       : std_logic;
   signal cart_ld_addr      : std_logic_vector(22 downto 0);
   signal cart_ld_data      : std_logic_vector(7 downto 0);
   signal cart_ld_ack       : std_logic;

   -- settings RAM, clk_main domain
   signal nv_we             : std_logic;
   signal nv_addr           : std_logic_vector(6 downto 0);
   signal nv_wdata          : std_logic_vector(7 downto 0);
   signal nv_rdata          : std_logic_vector(7 downto 0);
   signal nv_x16_we         : std_logic;

   -- keyboard, clk_main domain
   signal ps2_key           : std_logic_vector(10 downto 0);
   signal kbd_queue_count   : std_logic_vector(4 downto 0);
   signal kbd_nmi_req       : std_logic;
   signal kbd_reset_req     : std_logic;

   -- SNES pads, clk_main domain
   signal joy1              : std_logic_vector(11 downto 0);
   signal joy2              : std_logic_vector(11 downto 0);

   -- mouse, clk_main domain
   signal mouse_there       : std_logic_vector(2 downto 1);    -- port 2, port 1
   signal ps2_mouse         : std_logic_vector(24 downto 0);

   -- clk_video domain
   signal vga_r             : std_logic_vector(3 downto 0);
   signal vga_g             : std_logic_vector(3 downto 0);
   signal vga_b             : std_logic_vector(3 downto 0);
   signal vga_hs_n          : std_logic;
   signal vga_vs_n          : std_logic;
   signal pix_audio         : std_logic_vector(31 downto 0);
   signal sd_cs_n           : std_logic;
   signal sd_miso           : std_logic;

   -- clk_main domain
   signal main_audio        : std_logic_vector(31 downto 0);

begin

   reset_req <= smc_reset_req or kbd_reset_req;
   -- About 200 us after the MMCM has locked. Never again after that, so the menu item cannot reset the X16
   ram_wait  <= ram_2mb_i and not sdram_init_done;

   i_reset : entity work.x16_reset
      port map (
         cpu_clk_i           => clk_main_i,
         pix_clk_i           => clk_video_i,
         reset_hard_i        => reset_hard_i,
         reset_soft_i        => reset_soft_i,
         smc_reset_req_i     => reset_req,
         smc_power_off_req_i => smc_power_off_req,
         ram_wait_i          => ram_wait,
         cart_hold_i         => cart_hold,
         cpu_reset_n_o       => cpu_reset_n,
         pix_reset_n_o       => pix_reset_n
      ); -- i_reset

   i_machine : component x16_machine
      port map (
         cpu_clk           => clk_main_i,
         cpu_reset_n       => cpu_reset_n,
         pix_clk           => clk_video_i,
         pix_reset_n       => pix_reset_n,
         ram_2mb           => ram_2mb_i,
         cpu_65c02         => cpu_65c02_i,
         mem_clk           => clk_mem_i,
         sdram_rst         => mem_reset_i,
         sdram_init_done   => sdram_init_done,
         sdram_clk         => sdram_clk_o,
         sdram_cke         => sdram_cke_o,
         sdram_cs_n        => sdram_cs_n_o,
         sdram_ras_n       => sdram_ras_n_o,
         sdram_cas_n       => sdram_cas_n_o,
         sdram_we_n        => sdram_we_n_o,
         sdram_ba          => sdram_ba_o,
         sdram_a           => sdram_a_o,
         sdram_dqm         => sdram_dqm_o,
         sdram_dq_o        => sdram_dq_o,
         sdram_dq_oe_n     => sdram_dq_oe_n_o,
         sdram_dq_i        => sdram_dq_i,
         cart_tab_we       => cart_tab_we,
         cart_tab_bank     => cart_tab_bank,
         cart_tab_data     => cart_tab_data,
         cart_ld_req       => cart_ld_req,
         cart_ld_addr      => cart_ld_addr,
         cart_ld_data      => cart_ld_data,
         cart_ld_ack       => cart_ld_ack,
         rom_wr_clk        => rom_clk_i,
         rom_wr_en         => rom_we_i,
         rom_wr_addr       => rom_addr_i,
         rom_wr_data       => rom_data_i,
         smc_reset_req     => smc_reset_req,
         smc_power_off_req => smc_power_off_req,
         smc_act_led       => smc_act_led,
         ps2_key           => ps2_key,
         kbd_queue_count   => kbd_queue_count,
         nmi_req           => kbd_nmi_req,
         ps2_mouse         => ps2_mouse,
         ps2_mouse_wheel   => (others => '0'),        -- a 1351 has none
         joy1              => joy1,
         joy2              => joy2,
         rtc               => rtc_i,
         nv_we             => nv_we,
         nv_addr           => nv_addr,
         nv_wdata          => nv_wdata,
         nv_rdata          => nv_rdata,
         nv_x16_we         => nv_x16_we,
         vga_r             => vga_r,
         vga_g             => vga_g,
         vga_b             => vga_b,
         vga_hs_n          => vga_hs_n,
         vga_vs_n          => vga_vs_n,
         vga_de            => open,                   -- x16_video.vhd makes the blanks
         sd_cs_n           => sd_cs_n,
         sd_sck            => sd_clk_o,
         sd_mosi           => sd_mosi_o,
         sd_miso           => sd_miso,
         audio_l           => pix_audio(31 downto 16),
         audio_r           => pix_audio(15 downto 0)
      ); -- i_machine

   i_cart_loader : entity work.cart_loader
      port map (
         qnice_clk_i   => clk_qnice_i,
         qnice_rst_i   => reset_qnice_i,
         qnice_ce_i    => cart_ce_i,
         qnice_we_i    => cart_we_i,
         qnice_addr_i  => cart_addr_i,
         qnice_data_i  => cart_data_i,
         qnice_data_o  => cart_data_o,
         qnice_wait_o  => cart_wait_o,
         cpu_clk_i     => clk_main_i,
         cpu_reset_n_i => cpu_reset_n,
         hold_o        => cart_hold,
         tab_we_o      => cart_tab_we,
         tab_bank_o    => cart_tab_bank,
         tab_data_o    => cart_tab_data,
         ld_req_o      => cart_ld_req,
         ld_addr_o     => cart_ld_addr,
         ld_data_o     => cart_ld_data,
         ld_ack_i      => cart_ld_ack
      ); -- i_cart_loader

   i_nvram : entity work.nvram
      port map (
         qnice_clk_i   => clk_qnice_i,
         qnice_ce_i    => nvram_ce_i,
         qnice_we_i    => cart_we_i,
         qnice_addr_i  => cart_addr_i,
         qnice_data_i  => cart_data_i,
         qnice_data_o  => nvram_data_o,
         qnice_wait_o  => nvram_wait_o,
         cpu_clk_i     => clk_main_i,
         nv_we_o       => nv_we,
         nv_addr_o     => nv_addr,
         nv_data_o     => nv_wdata,
         nv_data_i     => nv_rdata,
         nv_x16_we_i   => nv_x16_we
      ); -- i_nvram

   i_keyboard : entity work.keyboard
      port map (
         clk_main_i      => clk_main_i,
         reset_n_i       => cpu_reset_n,
         key_num_i       => kb_key_num_i,
         key_pressed_n_i => kb_key_pressed_n_i,
         alt_layer_i     => alt_layer_i,
         queue_count_i   => kbd_queue_count,
         ps2_key_o       => ps2_key,
         nmi_req_o       => kbd_nmi_req,
         reset_req_o     => kbd_reset_req
      ); -- i_keyboard

   i_joypad : entity work.joypad
      port map (
         clk_main_i      => clk_main_i,
         reset_n_i       => cpu_reset_n,
         menu_open_i     => menu_open_i,
         keys_on_i       => joy_keys_i,
         mouse_i         => mouse_there,
         joy_1_n_i       => joy_1_fire_n_i & joy_1_up_n_i & joy_1_down_n_i & joy_1_left_n_i & joy_1_right_n_i,
         joy_2_n_i       => joy_2_fire_n_i & joy_2_up_n_i & joy_2_down_n_i & joy_2_left_n_i & joy_2_right_n_i,
         pot1_x_i        => pot1_x_i,
         pot1_y_i        => pot1_y_i,
         pot2_x_i        => pot2_x_i,
         pot2_y_i        => pot2_y_i,
         key_num_i       => kb_key_num_i,
         key_pressed_n_i => kb_key_pressed_n_i,
         joy1_o          => joy1,
         joy2_o          => joy2
      ); -- i_joypad

   i_mouse : entity work.mouse
      port map (
         clk_main_i      => clk_main_i,
         reset_n_i       => cpu_reset_n,
         menu_open_i     => menu_open_i,
         joy_1_fire_n_i  => joy_1_fire_n_i,
         joy_1_up_n_i    => joy_1_up_n_i,
         joy_2_fire_n_i  => joy_2_fire_n_i,
         joy_2_up_n_i    => joy_2_up_n_i,
         pot1_x_i        => pot1_x_i,
         pot1_y_i        => pot1_y_i,
         pot2_x_i        => pot2_x_i,
         pot2_y_i        => pot2_y_i,
         mouse_o         => mouse_there,
         ps2_mouse_o     => ps2_mouse
      ); -- i_mouse

   i_video : entity work.x16_video
      port map (
         pix_clk_i  => clk_video_i,
         vga_r_i    => vga_r,
         vga_g_i    => vga_g,
         vga_b_i    => vga_b,
         vga_hs_n_i => vga_hs_n,
         vga_vs_n_i => vga_vs_n,
         red_o      => video_red_o,
         green_o    => video_green_o,
         blue_o     => video_blue_o,
         hs_o       => video_hs_o,
         vs_o       => video_vs_o,
         hblank_o   => video_hblank_o,
         vblank_o   => video_vblank_o
      ); -- i_video

   -- One pixel per clock. The picture is already 31 kHz: M2M's scandoubler stays off, so the overlay (menu)
   -- runs at the same rate.
   video_ce_o     <= '1';
   video_ce_ovl_o <= '1';

   -- pix_audio is registered in clk_video and changes far less often than every two cycles of clk_main
   i_audio_pix2main : entity work.cdc_stable
      generic map (
         G_DATA_SIZE => 32
      )
      port map (
         src_clk_i  => clk_video_i,
         src_data_i => pix_audio,
         dst_clk_i  => clk_main_i,
         dst_data_o => main_audio
      ); -- i_audio_pix2main

   audio_left_o  <= signed(main_audio(31 downto 16));
   audio_right_o <= signed(main_audio(15 downto 0));

   -- A card that is not selected leaves MISO floating: the X16 then reads $FF, whatever the pin does
   sd_cs_n_o     <= sd_cs_n;
   sd_miso       <= sd_miso_i or sd_cs_n;

   -- The SMC gives a brightness, M2M's LED is on or off
   drive_led_o   <= '1' when smc_act_led /= x"00" else '0';

end architecture synthesis;
