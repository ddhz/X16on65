----------------------------------------------------------------------------------
-- Commander X16 for MEGA65 -- testbench of CORE/vhdl/mega65.vhd and main.vhd: what the M2M framework sees
--
-- Run: scripts/sim.sh tb main
-- sim-deps: @x16
-- sim-deps: M2M/vhdl/controllers/HDMI/types_pkg.vhd M2M/vhdl/av_pipeline/video_modes_pkg.vhd M2M/QNICE/vhdl/tools.vhd
-- sim-deps: M2M/vhdl/cdc_stable.vhd CORE/vhdl/globals.vhd CORE/vhdl/clk.vhd CORE/vhdl/x16_reset.vhd
-- sim-deps: sim/models/sdram_chip.sv
-- sim-deps: CORE/vhdl/x16_video.vhd CORE/vhdl/keyboard.vhd CORE/vhdl/joypad.vhd CORE/vhdl/mouse.vhd M2M/vhdl/qnice_csr.vhd CORE/vhdl/cart_loader.vhd CORE/vhdl/nvram.vhd CORE/vhdl/main.vhd CORE/vhdl/mega65.vhd
--
-- The testbench plays M2M's firmware: with the X16 in reset it writes a small ROM through the QNICE device, then
-- releases the reset. The program paints a white border, 4 pixels and 2 lines wide, around a coloured
-- area, and starts a tone. The X16's own ROM is not needed.
--
-- Checks, on every pixel clock of the frame between the first two vertical syncs:
--   - syncs active high: 96 pixels every 800, 2 lines every 525, also through an X16 reset, which must leave the picture alone;
--   - hblank and vblank active high, 160 pixels and 45 lines, starting 16 pixels and 10 lines before their sync;
--   - 640 x 480 active pixels, with the border in the outermost ones (so nothing is shifted or lost),
--     4-bit colours expanded to 8, black outside;
-- and: ROM bytes sent to another device, to addresses above 256 KB or to the control window are ignored;
-- both sound channels reach main_clk unchanged, and the tone swings both ways;
-- keyboard wiring, with a scan of 40 us instead of 1.1 ms: a key puts its two codes into the SMC's queue, CTRL + MEGA + INST/DEL resets
-- the X16 once, RUN/STOP + RESTORE makes the CPU run the NMI routine, which stops the tone;
-- joystick wiring: every line of both ports reaches its own bit of the X16's pads, and M2M's pause signal (menu open) releases the pads;
-- mouse wiring: paddle values, fire and up of both ports reach the packet for the X16, and a mouse releases its own port's pad (tb mouse: the rest);
-- menu bits, with every other bit at '0' (main_clk copy: but "2 MB RAM"): sound filter, port swap, CRT emulation and HDMI mode from the qnice_clk copy, buttons on keys from
-- the main_clk copy (the swap itself is M2M's);
-- SD card wiring: the program sends bytes over VERA's SPI and sends back what it received, so that chip select, SCK, MOSI and MISO
-- are all seen at the core's own ports; MISO is ignored while the card is not selected (tb dos: the card itself);
-- SDRAM wiring, with the chip model behind a tristate bus as in the board's top file: the program writes 16 bytes to banks 64-255 and
-- compares them; the testbench decodes row, bank, column and byte from the core's ports and compares them with the address written.
-- Every used address and data line is seen at '0' and at '1' (rows go up to 255). The X16 stays in reset until the controller is ready, but
-- only with the menu item on; switched off, it changes nothing until the next X16 reset, then the chip gets no access any more, only refreshes;
-- cartridge: the testbench plays M2M's firmware on the device named in C_CRTROMS_MAN (status, bytes, size, wait for the answer) with a
-- .crt of one ROM and one RAM bank; a second program copies a byte from one to the other, seen at the SDRAM's pins. The CPU chosen
-- in the menu counts from the next X16 reset on, seen by an opcode that differs. A C64 cartridge gives its error text, and the X16 starts without a cartridge (tb cart: the rest);
-- settings RAM: 89 bytes loaded through the device named in C_CRTROMS_AUTO are read back there, also after all the X16 resets, and are not
-- a change (tb rtc: the rest; that a write of the X16 is seen: tb boot, on x16_machine);
-- clock wiring: M2M's 65 bits reach main.vhd's port in the right order (tb boot: from the X16's port to TI$).
--
-- Not covered: menu texts and line numbers (scripts/check-menu.py), M2M's menu and settings file, drive led, M2M's own pipeline, the board's
-- top file (which pin each SD port reaches: scripts/elaborate.tcl).
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.globals.all;
use work.video_modes_pkg.all;

entity tb_main is
end entity tb_main;

architecture sim of tb_main is

   signal clk          : std_logic := '0';
   signal qnice_clk    : std_logic := '0';
   signal main_clk     : std_logic;
   signal main_rst     : std_logic;
   signal video_clk    : std_logic;
   signal reset_m2m    : std_logic := '0';
   signal reset_core   : std_logic := '0';
   signal qnice_reset  : std_logic := '1';               -- on from configuration, as QNICE's
   signal qnice_rst    : std_logic := '1';               -- the reset of qnice_clk's domain, not QNICE's reset bit above
   signal reset_hard   : std_logic;
   signal reset_soft   : std_logic;

   signal dev_id       : std_logic_vector(15 downto 0) := x"0000";
   signal dev_addr     : std_logic_vector(27 downto 0) := (others => '0');
   signal dev_data     : std_logic_vector(15 downto 0) := x"0000";
   signal dev_ce       : std_logic := '0';
   signal dev_we       : std_logic := '0';
   signal dev_q        : std_logic_vector(15 downto 0);
   signal dev_wait     : std_logic;
   signal scandoubler  : std_logic;

   signal ce, ce_ovl   : std_logic;
   signal r, g, b      : std_logic_vector(7 downto 0);
   signal hs, vs       : std_logic;
   signal hblank       : std_logic;
   signal vblank       : std_logic;
   signal left         : signed(15 downto 0);
   signal right        : signed(15 downto 0);

   signal painted      : boolean := false;               -- the program has finished: check the colours
   signal frames       : natural := 0;                   -- complete frames checked
   signal colour_frames: natural := 0;                   -- of which with colours
   signal n_positive   : natural := 0;
   signal n_negative   : natural := 0;

   -- M2M's keyboard scan
   signal keys         : std_logic_vector(79 downto 0) := (others => '0');
   signal key_num      : integer range 0 to 79 := 0;
   signal key_n        : std_logic;
   signal n_resets     : natural := 0;                   -- X16 resets started

   -- Joysticks, low active: fire, up, down, left, right. Paddle lines: 0 = open, 255 = button pressed
   signal joy_1_n      : std_logic_vector(4 downto 0) := (others => '1');
   signal joy_2_n      : std_logic_vector(4 downto 0) := (others => '1');
   signal pot1_x       : std_logic_vector(7 downto 0) := x"00";
   signal pot1_y       : std_logic_vector(7 downto 0) := x"00";
   signal pot2_x       : std_logic_vector(7 downto 0) := x"00";
   signal pot2_y       : std_logic_vector(7 downto 0) := x"00";
   signal menu_open    : std_logic := '0';
   signal rtc          : std_logic_vector(64 downto 0) := (others => '0');
   signal pads_checked : boolean := false;
   signal mouse_checked: boolean := false;
   signal main_done    : boolean := false;               -- p_main waits for the mouse check; no more resets
   signal pad_keys     : std_logic_vector(79 downto 0) := (others => '0');     -- pressed by p_pads

   -- Menu: line = bit. The comments are checked by scripts/check-menu.py
   constant C_MENU_HDMI_16_9_50  : natural := 5;  -- "720p 50 Hz 16:9"
   constant C_MENU_HDMI_16_9_60  : natural := 6;  -- "720p 60 Hz 16:9"
   constant C_MENU_HDMI_4_3_50   : natural := 7;  -- "576p 50 Hz 4:3"
   constant C_MENU_HDMI_5_4_50   : natural := 8;  -- "576p 50 Hz 5:4"
   constant C_MENU_HDMI_640_60   : natural := 9;  -- "640x480 60 Hz"
   constant C_MENU_HDMI_720_5994 : natural := 10; -- "720x480 59.94 Hz"
   constant C_MENU_SVGA_800_60   : natural := 11; -- "800x600 60 Hz"
   constant C_MENU_CRT_EMULATION : natural := 15; -- "HDMI: CRT emulation"
   constant C_MENU_SOUND_FILTER  : natural := 16; -- "Sound filter"
   constant C_MENU_ALT_LAYER     : natural := 26; -- "ALT: extra X16 keys"
   constant C_MENU_JOY_KEYS      : natural := 27; -- "Pad buttons on keys"
   constant C_MENU_JOY_SWAP      : natural := 28; -- "Swap joystick ports"
   constant C_MENU_RAM_2MB       : natural := 29; -- "2 MB RAM"
   constant C_MENU_CPU_65C816    : natural := 33; -- "65C816"
   constant C_MENU_CPU_65C02     : natural := 34; -- "65C02"
   signal qnice_osm    : std_logic_vector(255 downto 0) := (others => '0');
   signal main_osm     : std_logic_vector(255 downto 0) := (others => '0');
   signal video_mode   : video_mode_type;
   signal polyphase    : std_logic;
   signal filter       : std_logic;
   signal flip         : std_logic;
   signal menu_checked : boolean := false;

   signal sd_cs_n      : std_logic;
   signal sd_clk       : std_logic;
   signal sd_mosi      : std_logic;
   signal sd_miso      : std_logic := '0';
   signal n_sd_bytes   : natural := 0;                   -- bytes seen on the SPI pins

   -- SDRAM: the board's pins
   component sdram_chip is
      port (
         clk, cke, cs_n, ras_n, cas_n, we_n : in  std_logic;
         ba        : in  std_logic_vector(1 downto 0);
         a         : in  std_logic_vector(12 downto 0);
         dqm       : in  std_logic_vector(1 downto 0);
         dq_i      : in  std_logic_vector(15 downto 0);
         dq_oe_i   : in  std_logic;
         dq_o      : out std_logic_vector(15 downto 0);
         dq_oe_o   : out std_logic_vector(1 downto 0)
      );
   end component sdram_chip;
   signal ram_clk, ram_cke, ram_cs_n, ram_ras_n, ram_cas_n, ram_we_n : std_logic;
   signal ram_ba       : std_logic_vector(1 downto 0);
   signal ram_a        : std_logic_vector(12 downto 0);
   signal ram_dqm      : std_logic_vector(1 downto 0);
   signal ram_out      : std_logic_vector(15 downto 0);
   signal ram_oe_n     : std_logic_vector(15 downto 0);
   signal ram_dq       : std_logic_vector(15 downto 0);
   signal ram_in       : std_logic_vector(15 downto 0);
   signal chip_out     : std_logic_vector(15 downto 0);
   signal chip_oe      : std_logic_vector(1 downto 0);
   signal chip_drives  : std_logic;
   signal chip_clk     : std_logic;
   signal power        : std_logic := '0';
   signal n_ram_writes : natural := 0;
   signal n_ram_reads  : natural := 0;
   signal n_ram_act    : natural := 0;
   signal n_ram_ref    : natural := 0;
   signal count_resets : boolean := false;
   signal n_cart_loaded: natural := 0;                   -- SDRAM accesses above 4 MB: bytes written by the loader (X16 in reset),
   signal n_cart_reads : natural := 0;                   -- reads and writes by the program
   signal n_cart_writes: natural := 0;

   type bytes_t is array (natural range <>) of std_logic_vector(7 downto 0);

   -- {low byte of the VERA address $9Fxx, value}, written in this order
   constant C_WRITES : bytes_t := (
      x"25", x"00",
      x"20", x"00", x"21", x"FA", x"22", x"11",                   -- $1FA00: palette
      x"23", x"A5", x"23", x"03", x"23", x"FF", x"23", x"0F",     -- colour 0 = $3A5, colour 1 = $FFF
      x"20", x"C0", x"21", x"F9", x"22", x"11",                   -- $1F9C0: PSG voice 0
      x"23", x"00", x"23", x"2A", x"23", x"FF", x"23", x"3F",     -- 4 kHz, both sides, full volume, square
      x"2C", x"01",                                               -- border = colour 1
      x"25", x"02",
      x"29", x"01", x"2A", x"9F", x"2B", x"01", x"2C", x"EF",     -- area: 4..635, 2..477
      x"25", x"00",
      x"29", x"01");                                              -- VGA output on, no layer
   -- Then SPI, 6502 code. Bytes on MOSI: $A6, the answer to it, with the card deselected $3C and what was read then.
   constant C_SD_WAIT : bytes_t := (x"2C", x"3F", x"9F", x"30", x"FB");                      -- BIT $9F3F, BMI to it: busy
   constant C_SD_CODE : bytes_t :=
      bytes_t'(x"A9", x"01", x"8D", x"3F", x"9F", x"A9", x"A6", x"8D", x"3E", x"9F") & C_SD_WAIT &   -- select, fast; send $A6
      bytes_t'(x"AD", x"3E", x"9F", x"8D", x"3E", x"9F") & C_SD_WAIT &                               -- send back the answer
      bytes_t'(x"A9", x"00", x"8D", x"3F", x"9F", x"A9", x"3C", x"8D", x"3E", x"9F") & C_SD_WAIT &   -- deselect; send $3C
      bytes_t'(x"AD", x"3E", x"9F", x"8D", x"3E", x"9F") & C_SD_WAIT;                                -- send back what was read
   -- SDRAM: {RAM bank, page, low byte of the address, value}, used from the last to the first
   constant C_RAM : bytes_t := (
      x"40", x"A0", x"00", x"01",   x"41", x"A0", x"01", x"02",   x"42", x"A0", x"02", x"04",   x"44", x"A0", x"04", x"08",
      x"48", x"A0", x"08", x"10",   x"50", x"A0", x"10", x"20",   x"60", x"A0", x"20", x"40",   x"80", x"A0", x"40", x"80",
      x"FF", x"BF", x"FF", x"55",   x"FF", x"BF", x"FE", x"AA",   x"C0", x"A0", x"80", x"C3",   x"41", x"A1", x"00", x"3C",
      x"42", x"A2", x"00", x"99",   x"44", x"A4", x"00", x"66",   x"48", x"A8", x"00", x"0F",   x"50", x"B0", x"00", x"F0");
   constant C_RAM_N : natural := C_RAM'length / 4;
   -- 6502, at $C200, the table's columns from $C300 on, 32 bytes apart. A wrong byte: the program stops there, and no SPI byte follows
   constant C_RAM_HEAD : bytes_t := (
      x"BD", x"00", x"C3", x"85", x"00",  x"BD", x"20", x"C3", x"85", x"11",  x"BD", x"40", x"C3", x"85", x"10");
   constant C_RAM_CODE : bytes_t :=
      bytes_t'(x"A2", x"0F") & C_RAM_HEAD & bytes_t'(x"BD", x"60", x"C3", x"92", x"10", x"CA", x"10", x"E9") &   -- LDA $C360,X; STA ($10); DEX; BPL
      bytes_t'(x"A2", x"0F") & C_RAM_HEAD & bytes_t'(x"B2", x"10", x"DD", x"60", x"C3", x"D0", x"FE", x"CA", x"10", x"E7");  -- LDA ($10); CMP $C360,X; BNE *
   -- Second program, for the cartridge. Copies itself to $0200 (the ROM bank changes under it), then for ever: reads $C000 in bank 32
   -- and writes what it got to $C000 in bank 33, RAM of the cartridge. SEC, $C2 $01, BCS to the start: a 65C816 clears the carry (REP #1),
   -- for a 65C02 $C2 is a NOP of two bytes, so it reads but never writes
   constant C_CART_COPY : bytes_t := (x"A2", x"12", x"BD", x"20", x"C0", x"9D", x"00", x"02", x"CA", x"10", x"F7", x"4C", x"00", x"02");
   constant C_CART_CODE : bytes_t := (x"A9", x"20", x"85", x"01", x"AD", x"00", x"C0", x"38", x"C2", x"01", x"B0", x"F4",
                                       x"E6", x"01", x"8D", x"00", x"C0", x"80", x"ED");
   constant C_CRT_START : string  := "CX16 CARTRIDGE" & CR & LF & "01.00           ";
   constant C_C64_START : string  := "C64 CARTRIDGE   ";
   constant C_C64_TEXT  : string  := "For the C64, not X16 ";

   -- Byte `offset` of bank 32 in the cartridge file. The first one is $A7
   pure function cart_byte(offset : natural) return std_logic_vector is
   begin
      return std_logic_vector(to_unsigned((offset + 7 * (offset / 256)) mod 256, 8) xor x"A7");
   end function cart_byte;

   constant C_NMI_WRITES : bytes_t := (x"20", x"C2", x"21", x"F9", x"22", x"01", x"23", x"00");

begin

   clk       <= not clk after 5 ns;
   qnice_clk <= not qnice_clk after 10 ns;
   qnice_rst <= '0' after 200 ns;

   -- as in M2M/vhdl/top_mega65-r6.vhd
   reset_hard <= reset_m2m or qnice_reset or main_rst;
   reset_soft <= reset_core or qnice_reset;

   i_core : entity work.MEGA65_Core
      generic map (G_BOARD => "MEGA65_R6")
      port map (
         qnice_clk_i             => qnice_clk,
         qnice_rst_i             => qnice_rst,
         qnice_scandoubler_o     => scandoubler,
         qnice_osm_control_i     => qnice_osm,
         qnice_video_mode_o      => video_mode,
         qnice_ascal_polyphase_o => polyphase,
         qnice_audio_filter_o    => filter,
         qnice_flip_joyports_o   => flip,
         qnice_gp_reg_i          => (others => '0'),
         qnice_dev_id_i          => dev_id,
         qnice_dev_addr_i        => dev_addr,
         qnice_dev_data_i        => dev_data,
         qnice_dev_ce_i          => dev_ce,
         qnice_dev_we_i          => dev_we,
         qnice_dev_data_o        => dev_q,
         qnice_dev_wait_o        => dev_wait,
         hr_clk_i                => '0',
         hr_rst_i                => '0',
         hr_core_readdata_i      => (others => '0'),
         hr_core_readdatavalid_i => '0',
         hr_core_waitrequest_i   => '0',
         hr_high_i               => '0',
         hr_low_i                => '0',
         video_clk_o             => video_clk,
         video_ce_o              => ce,
         video_ce_ovl_o          => ce_ovl,
         video_red_o             => r,
         video_green_o           => g,
         video_blue_o            => b,
         video_vs_o              => vs,
         video_hs_o              => hs,
         video_hblank_o          => hblank,
         video_vblank_o          => vblank,
         clk_i                   => clk,
         main_clk_o              => main_clk,
         main_rst_o              => main_rst,
         main_reset_m2m_i        => reset_hard,
         main_reset_core_i       => reset_soft,
         main_pause_core_i       => menu_open,
         main_osm_control_i      => main_osm,
         main_qnice_gp_reg_i     => (others => '0'),
         main_audio_left_o       => left,
         main_audio_right_o      => right,
         main_kb_key_num_i       => key_num,
         main_kb_key_pressed_n_i => key_n,
         main_joy_1_up_n_i       => joy_1_n(3),
         main_joy_1_down_n_i     => joy_1_n(2),
         main_joy_1_left_n_i     => joy_1_n(1),
         main_joy_1_right_n_i    => joy_1_n(0),
         main_joy_1_fire_n_i     => joy_1_n(4),
         main_joy_2_up_n_i       => joy_2_n(3),
         main_joy_2_down_n_i     => joy_2_n(2),
         main_joy_2_left_n_i     => joy_2_n(1),
         main_joy_2_right_n_i    => joy_2_n(0),
         main_joy_2_fire_n_i     => joy_2_n(4),
         main_pot1_x_i           => pot1_x,
         main_pot1_y_i           => pot1_y,
         main_pot2_x_i           => pot2_x,
         main_pot2_y_i           => pot2_y,
         main_rtc_i              => rtc,
         sd_cs_n_o               => sd_cs_n,
         sd_clk_o                => sd_clk,
         sd_mosi_o               => sd_mosi,
         sd_miso_i               => sd_miso,
         sdram_clk_o             => ram_clk,
         sdram_cke_o             => ram_cke,
         sdram_cs_n_o            => ram_cs_n,
         sdram_ras_n_o           => ram_ras_n,
         sdram_cas_n_o           => ram_cas_n,
         sdram_we_n_o            => ram_we_n,
         sdram_ba_o              => ram_ba,
         sdram_a_o               => ram_a,
         sdram_dqm_o             => ram_dqm,
         sdram_dq_o              => ram_out,
         sdram_dq_oe_n_o         => ram_oe_n,
         sdram_dq_i              => ram_in,
         iec_clk_n_i             => '1',
         iec_data_n_i            => '1',
         iec_srq_n_i             => '1',
         cart_dma_i              => '1',
         cart_reset_i            => '1',
         cart_game_i             => '1',
         cart_exrom_i            => '1',
         cart_nmi_i              => '1',
         cart_irq_i              => '1',
         cart_roml_i             => '1',
         cart_romh_i             => '1',
         cart_ba_i               => '1',
         cart_rw_i               => '1',
         cart_io1_i              => '1',
         cart_io2_i              => '1',
         cart_a_i                => (others => '1'),
         cart_d_i                => (others => '1')
      );

   -- SDRAM on a tristate bus, buffers as in patches/0004
   g_dq : for i in 15 downto 0 generate
      ram_dq(i) <= ram_out(i) when ram_oe_n(i) = '0' else 'Z';
      ram_dq(i) <= chip_out(i) when chip_oe(i / 8) = '1' else 'Z';
   end generate g_dq;
   ram_in      <= transport to_x01(ram_dq) after 3 ns;                        -- clock out + board + data in
   chip_drives <= '1' when ram_oe_n = x"0000" else '0';
   chip_clk    <= ram_clk and power;                                          -- no edges before the MMCM has locked

   p_power : process
   begin
      wait until main_rst = '0';
      wait until falling_edge(ram_clk);
      power <= '1' after 1 ns;
      wait;
   end process p_power;

   i_chip : component sdram_chip
      port map (
         clk => chip_clk, cke => ram_cke, cs_n => ram_cs_n, ras_n => ram_ras_n, cas_n => ram_cas_n, we_n => ram_we_n,
         ba => ram_ba, a => ram_a, dqm => ram_dqm, dq_i => ram_dq, dq_oe_i => chip_drives, dq_o => chip_out, dq_oe_o => chip_oe
      );

   -- Every access of the program, in its order: 16 writes, 16 reads, after each reset the same
   p_ram : process (chip_clk)
      alias cpu_reset_n is << signal .tb_main.i_core.i_main.cpu_reset_n : std_logic >>;
      constant C_CART32 : natural := 4194304 + 32 * 16384;
      variable row   : natural;
      variable n, i  : natural;
      variable byte_address, expected : natural;
      variable cmd   : std_logic_vector(2 downto 0);
   begin
      if rising_edge(chip_clk) and ram_cs_n = '0' then
         assert ram_oe_n = x"0000" or ram_oe_n = x"FFFF" report "SDRAM: only some data pins are driven" severity failure;
         cmd := ram_ras_n & ram_cas_n & ram_we_n;
         case cmd is
            when "001" => n_ram_ref <= n_ram_ref + 1;
            when "011" =>
               n_ram_act <= n_ram_act + 1;
               row := to_integer(unsigned(ram_a));
            when "100" | "101" =>
               n := (n_ram_writes + n_ram_reads) mod C_RAM_N;
               i := 4 * (C_RAM_N - 1 - n);
               expected := to_integer(unsigned(C_RAM(i))) * 8192 + to_integer(unsigned(C_RAM(i + 1)) - x"A0") * 256 +
                           to_integer(unsigned(C_RAM(i + 2)));
               -- row | bank | column | byte
               byte_address := row * 8192 + to_integer(unsigned(ram_ba)) * 2048 + to_integer(unsigned(ram_a(9 downto 0))) * 2;
            when others => null;
         end case;
         if (cmd = "100" or cmd = "101") and byte_address >= 4194304 then
            if ram_dqm = "01" then byte_address := byte_address + 1; end if;
            if cmd = "101" then
               assert cpu_reset_n = '1' and byte_address = C_CART32
                  report "cartridge: read at " & integer'image(byte_address) severity failure;
               n_cart_reads <= n_cart_reads + 1;
            elsif cpu_reset_n = '1' then
               assert byte_address = C_CART32 + 16384 and ram_dq(7 downto 0) = cart_byte(0)
                  report "cartridge: the program writes " & to_hstring(ram_dq) & " at " & integer'image(byte_address) severity failure;
               n_cart_writes <= n_cart_writes + 1;
            else
               n_cart_loaded <= n_cart_loaded + 1;
            end if;
         elsif cmd = "100" or cmd = "101" then
            if cmd = "100" then
               assert ram_dqm = "01" or ram_dqm = "10" report "SDRAM: byte masks of a write" severity failure;
               if ram_dqm = "01" then byte_address := byte_address + 1; end if;
               assert ram_dq = C_RAM(i + 3) & C_RAM(i + 3) report "SDRAM: data written " & to_hstring(ram_dq) severity failure;
               n_ram_writes <= n_ram_writes + 1;
            else
               assert ram_dqm = "00" report "SDRAM: byte masks of a read" severity failure;
               expected := expected - expected mod 2;
               n_ram_reads <= n_ram_reads + 1;
            end if;
            assert byte_address = expected
               report "SDRAM: address " & integer'image(byte_address) & " instead of " & integer'image(expected) severity failure;
         end if;
      end if;
   end process p_ram;

   -- Picture. x and y are the position after the start of the vertical sync, counted by the testbench alone
   p_check : process (video_clk)
      variable started  : boolean := false;
      variable vs_was   : std_logic := '1';
      variable colours  : boolean := false;              -- this frame's colours are checked
      variable x        : natural;                       -- 0..799, 0 = first active pixel
      variable y        : natural;                       -- 0..524, 0 = first active line
      variable de       : boolean;
      variable rgb      : std_logic_vector(23 downto 0);
      variable expected : std_logic_vector(23 downto 0);

      procedure check(ok : boolean; what : string) is
      begin
         assert ok report what & " at pixel " & integer'image(x) & ", line " & integer'image(y) &
            ", frame " & integer'image(frames) severity failure;
      end procedure check;

      function active(v : boolean) return std_logic is
      begin
         if v then return '1'; else return '0'; end if;
      end function active;
   begin
      if rising_edge(video_clk) then
         if started then
            if x = 799 then
               x := 0;
               if y = 524 then y := 0; else y := y + 1; end if;
            else
               x := x + 1;
            end if;
            if x = 0 and y = 490 then
               frames <= frames + 1;
               if colours then colour_frames <= colour_frames + 1; end if;
               colours := painted;
            end if;
         elsif vs = '1' and vs_was = '0' then            -- the vertical sync starts at pixel 0 of line 490
            started := true;
            x := 0;
            y := 490;
            colours := painted;
         end if;
         vs_was := vs;

         if started then
            check(hs = active(x >= 656 and x < 752), "horizontal sync");
            check(vs = active(y >= 490 and y < 492), "vertical sync");
            check(hblank = active(x >= 640), "horizontal blank");
            check(vblank = active(y >= 480), "vertical blank");
            check(ce = '1' and ce_ovl = '1' and scandoubler = '0', "clock enables, scandoubler");
            de  := hblank = '0' and vblank = '0';
            rgb := r & g & b;
            if not de then
               check(rgb = x"000000", "colour in the blank");
            elsif colours then
               if x < 4 or x >= 636 or y < 2 or y >= 478 then
                  expected := x"FFFFFF";
               else
                  expected := x"33AA55";
               end if;
               check(rgb = expected, "colour " & to_hstring(rgb) & " instead of " & to_hstring(expected));
            end if;
         end if;
      end if;
   end process p_check;

   -- Left and right change at different times (VERA sends them one after the other), so they may differ.
   -- What must hold: every pair in main_clk was, shortly before, the pair in pix_clk.
   p_audio : process (main_clk, video_clk)
      alias pix_audio is << signal .tb_main.i_core.i_main.pix_audio : std_logic_vector(31 downto 0) >>;
      type history_t is array (0 to 3) of std_logic_vector(31 downto 0);
      variable history : history_t := (others => (others => 'U'));
      variable now_out : std_logic_vector(31 downto 0);
      variable found   : boolean;
   begin
      if rising_edge(video_clk) and pix_audio /= history(0) then
         history := pix_audio & history(0 to 2);
      end if;
      if rising_edge(main_clk) and painted then
         now_out := std_logic_vector(left) & std_logic_vector(right);
         found   := false;
         for i in history'range loop
            found := found or now_out = history(i);
         end loop;
         assert found report "sound " & to_hstring(now_out) & " was not in pix_clk" severity failure;
         if left > 1000 and right > 1000 then n_positive <= n_positive + 1; end if;
         if left < -1000 and right < -1000 then n_negative <= n_negative + 1; end if;
      end if;
   end process p_audio;

   key_n <= not (keys(key_num) or pad_keys(key_num));
   p_scan : process
   begin
      for i in 1 to 4 loop wait until rising_edge(main_clk); end loop;
      key_num <= (key_num + 1) mod 80;
   end process p_scan;

   p_resets : process (main_clk)
      alias cpu_reset_n is << signal .tb_main.i_core.i_main.cpu_reset_n : std_logic >>;
      variable was : std_logic := '0';
   begin
      if rising_edge(main_clk) then
         if was = '1' and cpu_reset_n = '0' and count_resets then n_resets <= n_resets + 1; end if;
         was := cpu_reset_n;
      end if;
   end process p_resets;

   -- After the last reset of the X16 in p_main (CTRL + MEGA + INST/DEL)
   p_pads : process
      alias joy1 is << signal .tb_main.i_core.i_main.joy1 : std_logic_vector(11 downto 0) >>;
      alias main_rtc is << signal .tb_main.i_core.i_main.rtc_i : std_logic_vector(64 downto 0) >>;
      alias joy2 is << signal .tb_main.i_core.i_main.joy2 : std_logic_vector(11 downto 0) >>;

      alias mouse_there is << signal .tb_main.i_core.i_main.mouse_there : std_logic_vector(2 downto 1) >>;
      alias ps2_mouse is << signal .tb_main.i_core.i_main.ps2_mouse : std_logic_vector(24 downto 0) >>;

      -- Bits: Start, Select, R, L, Y, X, B, A, Up, Down, Left, Right
      procedure expect(pad1, pad2 : std_logic_vector(11 downto 0); what : string) is
      begin
         assert joy1 = pad1 and joy2 = pad2
            report "joysticks, " & what & ": pads " & to_hstring(joy1) & " " & to_hstring(joy2) severity failure;
      end procedure expect;

      type masks_t is array (0 to 4) of std_logic_vector(11 downto 0);
      constant C_MASKS : masks_t := (x"001", x"002", x"004", x"008", x"020");      -- right, left, down, up, fire = B
   begin
      wait until n_resets = 2;
      wait for 100 us;
      expect(x"000", x"000", "nothing pressed");
      for i in 0 to 4 loop
         joy_1_n(i) <= '0';
         wait for 1 us;
         expect(C_MASKS(i), x"000", "port 1, line " & integer'image(i));
         joy_1_n(i) <= '1';
         joy_2_n(i) <= '0';
         wait for 1 us;
         expect(x"000", C_MASKS(i), "port 2, line " & integer'image(i));
         joy_2_n(i) <= '1';
      end loop;
      -- One press on each paddle line, 100 us apart, so that every line is seen alone in between
      pot1_x <= x"FF";
      wait for 100 us;
      pot1_y <= x"FF";
      wait for 100 us;
      pot2_x <= x"FF";
      wait for 100 us;
      pot2_y <= x"FF";
      wait for 2750 us;                                                       -- 3.05 ms after the first
      expect(x"010", x"000", "port 1 POTX");
      wait for 100 us;
      expect(x"050", x"000", "port 1 POTY");
      wait for 100 us;
      expect(x"050", x"010", "port 2 POTX");
      wait for 100 us;
      expect(x"050", x"050", "port 2 POTY");
      -- Buttons on keys: D = L. A scan takes 40 us
      pad_keys(18) <= '1';
      wait for 200 us;
      expect(x"050", x"050", "key D, menu item off");
      main_osm(C_MENU_JOY_KEYS) <= '1';
      wait for 1 us;
      expect(x"150", x"050", "key D, menu item on");
      pad_keys(18) <= '0';
      wait for 200 us;
      expect(x"050", x"050", "key D released");
      menu_open <= '1';
      wait for 1 us;
      expect(x"000", x"000", "menu open");
      rtc <= '1' & x"4006260705215840";
      wait for 1 us;
      assert main_rtc = rtc report "clock: M2M's value does not reach main.vhd" severity failure;
      pads_checked <= true;

      -- A 1351 mouse in each port: recognised after 50 ms, while p_main goes on and resets the X16. Values fall to the right and up
      menu_open <= '0';
      pot1_x <= x"80"; pot1_y <= x"80"; pot2_x <= x"80"; pot2_y <= x"80";
      if not main_done then wait until main_done; end if;
      if mouse_there /= "11" then wait until mouse_there = "11" for 60 ms; end if;
      assert mouse_there = "11" report "mice not seen: " & to_hstring(mouse_there) severity failure;
      wait for 20100 us;                                                      -- the last packet or reset is 20 ms ago
      assert ps2_mouse(23 downto 0) = x"000000" report "mouse at rest: " & to_hstring(ps2_mouse) severity failure;
      joy_1_n(4) <= '0';
      wait for 10 us;
      assert ps2_mouse(23 downto 0) = x"000009" report "mouse in port 1: left button, " & to_hstring(ps2_mouse) severity failure;
      joy_1_n(4) <= '1'; joy_1_n(3) <= '0';
      pot1_x <= x"7E"; pot1_y <= x"7A";                                       -- 1 and 3 steps
      wait for 20100 us;
      assert ps2_mouse(23 downto 0) = x"03010A" report "mouse in port 1: movement, right button, " & to_hstring(ps2_mouse) severity failure;
      joy_1_n(3) <= '1'; joy_2_n(4) <= '0';
      pot2_x <= x"76"; pot2_y <= x"6C";                                       -- 5 and 10 steps
      wait for 20100 us;
      assert ps2_mouse(23 downto 0) = x"0A0509" report "mouse in port 2: movement, left button, " & to_hstring(ps2_mouse) severity failure;
      joy_1_n(4) <= '0'; joy_2_n(3) <= '0';
      wait for 10 us;
      expect(x"000", x"000", "two mice");
      pot2_x <= x"00"; pot2_y <= x"00";                                       -- pulled out: that port is a pad again
      wait for 10100 us;
      expect(x"000", x"028", "mouse in port 1 only");
      mouse_checked <= true;
      wait;
   end process p_pads;

   -- SPI mode 0, card side. The program runs after each reset and always sends the same four bytes. The answers have no two
   -- equal halves, and MISO is '0' in the bytes sent with the card deselected: the X16 must read $FF there.
   p_sd : process
      constant C_MOSI   : bytes_t(0 to 3) := (x"A6", x"59", x"3C", x"FF");
      constant C_MISO   : bytes_t(0 to 3) := (x"59", x"C5", x"00", x"00");
      constant C_CS_N   : std_logic_vector(0 to 3) := "0011";
      variable received : std_logic_vector(7 downto 0);
      variable rose     : time;
   begin
      for i in 0 to 3 loop
         for b in 7 downto 0 loop
            sd_miso <= C_MISO(i)(b);
            wait until rising_edge(sd_clk);
            assert b = 7 or now - rose = 80 ns report "SD card: SCK is not 12.5 MHz" severity failure;
            rose := now;
            assert sd_cs_n = C_CS_N(i) report "SD card: chip select in byte " & integer'image(i) severity failure;
            received(b) := sd_mosi;
            wait until falling_edge(sd_clk);
         end loop;
         assert received = C_MOSI(i)
            report "SD card: byte " & integer'image(i) & " on MOSI is " & to_hstring(received) severity failure;
         n_sd_bytes <= n_sd_bytes + 1;
      end loop;
   end process p_sd;

   -- One menu bit of QNICE's copy at a time; combinational
   p_menu : process
      type lines_t is array (natural range <>) of natural;
      type modes_t is array (natural range <>) of video_mode_type;
      constant C_LINES : lines_t := (C_MENU_HDMI_16_9_50, C_MENU_HDMI_16_9_60, C_MENU_HDMI_4_3_50, C_MENU_HDMI_5_4_50,
                                     C_MENU_HDMI_640_60, C_MENU_HDMI_720_5994, C_MENU_SVGA_800_60);
      constant C_MODES : modes_t := (C_VIDEO_HDMI_16_9_50, C_VIDEO_HDMI_16_9_60, C_VIDEO_HDMI_4_3_50, C_VIDEO_HDMI_5_4_50,
                                     C_VIDEO_HDMI_640_60, C_VIDEO_HDMI_720_5994, C_VIDEO_SVGA_800_60);

      function is_one(v : boolean) return std_logic is
      begin
         if v then return '1'; else return '0'; end if;
      end function is_one;
   begin
      for i in qnice_osm'reverse_range loop
         qnice_osm    <= (others => '0');
         qnice_osm(i) <= '1';
         wait for 10 ns;
         assert filter = is_one(i = C_MENU_SOUND_FILTER) and flip = is_one(i = C_MENU_JOY_SWAP) and
            polyphase = is_one(i = C_MENU_CRT_EMULATION)
            report "menu bit " & integer'image(i) & ": sound filter, port swap or CRT emulation" severity failure;
         for m in C_LINES'range loop
            assert i /= C_LINES(m) or video_mode = C_MODES(m)
               report "menu bit " & integer'image(i) & ": HDMI mode" severity failure;
         end loop;
      end loop;
      menu_checked <= true;
      wait;
   end process p_menu;

   p_main : process
      alias queue is << signal .tb_main.i_core.i_main.kbd_queue_count : std_logic_vector(4 downto 0) >>;
      alias cpu_reset_n is << signal .tb_main.i_core.i_main.cpu_reset_n : std_logic >>;

      -- One write of QNICE: signals change after its rising edge
      procedure qnice_write(id : std_logic_vector(15 downto 0); addr : natural; data : std_logic_vector(7 downto 0)) is
      begin
         wait until rising_edge(qnice_clk);
         dev_id   <= id after 1 ns;
         dev_addr <= std_logic_vector(to_unsigned(addr, 28)) after 1 ns;
         dev_data <= x"00" & data after 1 ns;
         dev_ce   <= '1' after 1 ns;
         dev_we   <= '1' after 1 ns;
         wait until rising_edge(qnice_clk);
         dev_ce   <= '0' after 1 ns;
         dev_we   <= '0' after 1 ns;
      end procedure qnice_write;

      procedure rom(addr : natural; data : std_logic_vector(7 downto 0)) is
      begin
         qnice_write(C_CRTROMS_AUTO(1), addr, data);
      end procedure rom;

      -- Settings RAM: strobe held while the device says wait
      procedure nv_access(write : boolean; addr : natural; data : inout std_logic_vector(15 downto 0)) is
      begin
         wait until rising_edge(qnice_clk);
         dev_id   <= C_CRTROMS_AUTO(5) after 1 ns;
         dev_addr <= std_logic_vector(to_unsigned(addr, 28)) after 1 ns;
         dev_data <= data after 1 ns;
         dev_ce   <= '1' after 1 ns;
         if write then dev_we <= '1' after 1 ns; end if;
         for i in 1 to 101 loop
            assert i < 101 report "settings RAM: QNICE waits without end" severity failure;
            wait for 18 ns;
            exit when dev_wait = '0';
            wait until rising_edge(qnice_clk);
         end loop;
         if not write then data := dev_q; end if;
         wait until rising_edge(qnice_clk);
         dev_ce   <= '0' after 1 ns;
         dev_we   <= '0' after 1 ns;
      end procedure nv_access;

      procedure nv_check(what : string) is
         variable w : std_logic_vector(15 downto 0);
      begin
         for i in 0 to 88 loop
            nv_access(false, i, w);
            assert unsigned(w) = (i * 37 + 5) mod 256 report "settings RAM, " & what & ": byte " & integer'image(i) & " is " & to_hstring(w) severity failure;
         end loop;
         nv_access(false, 16#FFFF000#, w);
         assert w = x"0000" report "settings RAM, " & what & ": changed" severity failure;
      end procedure nv_check;

      -- As QNICE accesses the cartridge device: strobe held while the device says wait
      procedure cart_write(addr : natural; data : std_logic_vector(15 downto 0)) is
      begin
         wait until rising_edge(qnice_clk);
         dev_id   <= C_CRTROMS_MAN(1) after 1 ns;
         dev_addr <= std_logic_vector(to_unsigned(addr, 28)) after 1 ns;
         dev_data <= data after 1 ns;
         dev_ce   <= '1' after 1 ns;
         dev_we   <= '1' after 1 ns;
         for i in 1 to 10001 loop
            assert i < 10001 report "cartridge: QNICE waits without end" severity failure;
            wait for 18 ns;
            exit when dev_wait = '0';
            wait until rising_edge(qnice_clk);
         end loop;
         wait until rising_edge(qnice_clk);
         dev_ce   <= '0' after 1 ns;
         dev_we   <= '0' after 1 ns;
      end procedure cart_write;

      procedure cart_read(addr : natural; data : out std_logic_vector(15 downto 0)) is
      begin
         wait until rising_edge(qnice_clk);
         dev_id   <= C_CRTROMS_MAN(1) after 1 ns;
         dev_addr <= std_logic_vector(to_unsigned(addr, 28)) after 1 ns;
         dev_ce   <= '1' after 1 ns;
         wait for 18 ns;
         assert dev_wait = '0' report "cartridge: wait on a read" severity failure;
         data := dev_q;
         wait until rising_edge(qnice_clk);
         dev_ce   <= '0' after 1 ns;
      end procedure cart_read;

      constant C_CSR : natural := 16#FFFF000#;

      -- The end of a file, as HANDLE_CRTROM_M does: size, "complete", then ask for the answer
      procedure cart_end(size : natural; answer : natural) is
         variable w : std_logic_vector(15 downto 0) := x"0000";
      begin
         assert cpu_reset_n = '0' report "cartridge: the X16 runs while a file is loaded" severity failure;
         cart_write(C_CSR + 1, std_logic_vector(to_unsigned(size mod 65536, 16)));
         cart_write(C_CSR + 2, std_logic_vector(to_unsigned(size / 65536, 16)));
         cart_write(C_CSR, x"0003");
         for i in 1 to 100000 loop
            cart_read(C_CSR + 16#10#, w);
            exit when w = x"0002" or w = x"0003";
         end loop;
         assert unsigned(w) = answer report "cartridge: the answer is " & to_hstring(w) severity failure;
         wait for 20 us;
         assert cpu_reset_n = '1' report "cartridge: the X16 does not start after the answer" severity failure;
      end procedure cart_end;

      -- Does the program reach the cartridge?
      procedure cart_seen(yes : boolean; what : string; c02 : boolean := false) is
         variable r, w : natural;
         variable writes : boolean;
      begin
         wait for 50 us;
         r := n_cart_reads;
         w := n_cart_writes;
         wait for 200 us;
         writes := yes and not c02;
         assert (n_cart_reads > r + 20) = yes and (n_cart_reads = r) = not yes and
                (n_cart_writes > w + 20) = writes and (n_cart_writes = w) = not writes
            report "cartridge, " & what & ": " & integer'image(n_cart_reads - r) & " reads, " & integer'image(n_cart_writes - w) & " writes"
            severity failure;
      end procedure cart_seen;

      variable word : std_logic_vector(15 downto 0);
      variable a    : natural := 0;                      -- $C000 = byte 0 of ROM bank 0
      variable loop_lo, loop_hi : std_logic_vector(7 downto 0);
   begin
      assert C_CRTROMS_MAN_NUM = 1 and C_CRTROMS_MAN(0) = C_CRTROMTYPE_DEVICE and C_CRTROMS_MAN(1) /= C_CRTROMS_AUTO(1)
         report "cartridge device" severity failure;
      assert C_CRTROMS_AUTO_NUM = 2 and C_CRTROMS_AUTO_NAMES = "/X16/rom.bin" & ENDSTR & "/X16/x16nvram" & ENDSTR and
             C_CRTROMS_AUTO(6) = C_CRTROMTYPE_OPTIONAL and C_CRTROMS_AUTO(7) = x"000D" and C_CRTROMS_AUTO(8) = x"EEEE"
         report "automatic ROM loading: number or name" severity failure;

      wait until main_rst = '0';
      for i in 0 to C_WRITES'length / 2 - 1 loop
         rom(a, x"A9"); rom(a + 1, C_WRITES(2 * i + 1));                      -- LDA #value
         rom(a + 2, x"8D"); rom(a + 3, C_WRITES(2 * i)); rom(a + 4, x"9F");   -- STA $9Fxx
         a := a + 5;
      end loop;
      rom(a, x"4C"); rom(a + 1, x"00"); rom(a + 2, x"C2");                    -- JMP $C200
      a := a + 3;
      for i in C_RAM_CODE'range loop
         rom(16#200# + i, C_RAM_CODE(i));
      end loop;
      rom(16#200# + C_RAM_CODE'length, x"4C");                                -- and back
      rom(16#201# + C_RAM_CODE'length, std_logic_vector(to_unsigned(a mod 256, 8)));
      rom(16#202# + C_RAM_CODE'length, x"C0");
      for i in 0 to C_RAM_N - 1 loop
         for column in 0 to 3 loop
            rom(16#300# + 32 * column + i, C_RAM(4 * i + column));
         end loop;
      end loop;
      for i in C_SD_CODE'range loop
         rom(a, C_SD_CODE(i));
         a := a + 1;
      end loop;
      assert a < 16#FD# report "the program reaches the NMI routine" severity failure;
      loop_lo := std_logic_vector(to_unsigned(a mod 256, 8));
      loop_hi := std_logic_vector(to_unsigned(16#C0# + a / 256, 8));
      rom(a, x"4C"); rom(a + 1, loop_lo); rom(a + 2, loop_hi);                -- JMP to itself
      rom(16#3FFC#, x"00"); rom(16#3FFD#, x"C0");                             -- reset vector
      a := 16#100#;                                                           -- NMI routine: volume of voice 0 = 0
      for i in 0 to C_NMI_WRITES'length / 2 - 1 loop
         rom(a, x"A9"); rom(a + 1, C_NMI_WRITES(2 * i + 1));
         rom(a + 2, x"8D"); rom(a + 3, C_NMI_WRITES(2 * i)); rom(a + 4, x"9F");
         a := a + 5;
      end loop;
      rom(a, x"4C"); rom(a + 1, std_logic_vector(to_unsigned(a mod 256, 8))); rom(a + 2, x"C1");
      rom(16#3FFA#, x"00"); rom(16#3FFB#, x"C1");                             -- NMI vector

      for i in 0 to 88 loop
         word := std_logic_vector(to_unsigned((i * 37 + 5) mod 256, 16));
         nv_access(true, i, word);
      end loop;
      nv_check("loaded");

      -- None of these may reach the ROM: they would destroy its first instruction or the vector
      qnice_write(C_CRTROMS_MAN(1), 0, x"DB");                                -- DB = STP
      qnice_write(x"0103", 0, x"DB");
      rom(16#40000#, x"DB");
      rom(16#FFFF000#, x"DB");
      rom(16#FFFFFFD#, x"DB");
      wait for 1 us;
      -- 512 KB: the X16 starts at once. 2 MB: only when the SDRAM is ready, about 201 us after the MMCM locked
      qnice_reset <= '0';
      wait for 5 us;
      assert cpu_reset_n = '1' report "512 KB: the X16 waits for the SDRAM" severity failure;
      qnice_reset <= '1';
      main_osm(C_MENU_RAM_2MB) <= '1';
      wait for 5 us;
      count_resets <= true;
      qnice_reset <= '0';
      wait for 50 us;
      assert cpu_reset_n = '0' and n_ram_ref = 0 report "2 MB: the X16 does not wait for the SDRAM" severity failure;
      wait until cpu_reset_n = '1' for 300 us;
      assert cpu_reset_n = '1' and n_ram_ref = 8 report "2 MB: start of the SDRAM" severity failure;

      wait for 1500 us;
      assert n_ram_writes = C_RAM_N and n_ram_reads = C_RAM_N and n_ram_ref > 100
         report "SDRAM: " & integer'image(n_ram_writes) & " writes, " & integer'image(n_ram_reads) & " reads" severity failure;
      assert frames = 0 and vblank = '0' report "the program must finish before the first vertical sync" severity failure;
      assert n_sd_bytes = 4 report "SD card: " & integer'image(n_sd_bytes) & " bytes instead of 4" severity failure;
      painted <= true;

      -- An X16 reset in the middle of the checked frame. VERA has no reset, so neither the syncs nor the picture may
      -- change; the program then runs again and writes the same values.
      wait until vs = '1';
      wait for 8 ms;
      reset_core <= '1';
      wait for 20 us;
      reset_core <= '0';
      wait for 2 ms;                                                          -- tone again; keys are ignored for 2 scans

      assert n_resets = 1 and unsigned(queue) = 0 report "keyboard: resets or key codes without a key" severity failure;
      keys(10) <= '1';                                                        -- A
      wait for 200 us;
      assert unsigned(queue) = 1 report "keyboard: the press of A is not in the SMC's queue" severity failure;
      keys(10) <= '0';
      wait for 200 us;
      assert unsigned(queue) = 2 report "keyboard: the release of A is not in the SMC's queue" severity failure;
      keys(75) <= '1';                                                        -- RESTORE
      wait for 200 us;
      keys(75) <= '0';
      wait for 200 us;
      assert unsigned(queue) = 2 report "keyboard: a key code from RESTORE" severity failure;
      keys(66) <= '1';                                                        -- ALT, menu item off, then on
      wait for 200 us;
      keys(66) <= '0';
      wait for 200 us;
      assert unsigned(queue) = 4 report "keyboard: ALT does not reach the SMC's queue, menu item off" severity failure;
      main_osm(C_MENU_ALT_LAYER) <= '1';
      keys(66) <= '1';
      wait for 200 us;
      keys(66) <= '0';
      wait for 200 us;
      assert unsigned(queue) = 4 report "keyboard: ALT reaches the SMC's queue, menu item on" severity failure;
      keys(58) <= '1'; keys(61) <= '1'; keys(0) <= '1';                       -- CTRL + MEGA + INST/DEL, menu item still on
      wait for 400 us;
      assert n_resets = 2 and unsigned(queue) = 0 report "keyboard: not one reset" severity failure;
      main_osm(C_MENU_ALT_LAYER) <= '0';
      keys <= (others => '0');
      wait for 2 ms;
      assert left /= 0 or right /= 0 report "no tone before the NMI" severity failure;
      keys(63) <= '1'; keys(75) <= '1';                                       -- RUN/STOP + RESTORE
      wait for 400 us;
      for i in 1 to 10 loop
         assert left = 0 and right = 0 report "keyboard: the NMI routine did not run" severity failure;
         wait for 50 us;
      end loop;
      keys <= (others => '0');
      wait for 200 us;
      assert n_resets = 2 report "keyboard: too many resets" severity failure;
      wait until colour_frames = 1;
      assert pads_checked report "the joysticks were not checked" severity failure;
      assert n_sd_bytes = 12 report "SD card: not 4 bytes after each of the 3 resets" severity failure;
      assert menu_checked report "the menu bits were not checked" severity failure;

      -- "2 MB RAM" off: nothing happens before the next X16 reset; after it, the program finds no RAM in the first bank it reads and stops
      main_osm(C_MENU_RAM_2MB) <= '0';
      wait for 100 us;
      assert n_resets = 2 and n_ram_writes = 3 * C_RAM_N and n_ram_reads = 3 * C_RAM_N and n_ram_act = 6 * C_RAM_N
         report "SDRAM: accesses after 3 resets, or the menu item resets the X16" severity failure;
      reset_core <= '1';
      wait for 20 us;
      reset_core <= '0';
      wait for 2 ms;
      assert n_ram_act = 6 * C_RAM_N and n_sd_bytes = 12 report "2 MB switched off: the SDRAM is still used" severity failure;

      -- Cartridge, with 512 KB. Another program first: the ROM is written with the X16 in reset
      reset_core <= '1';
      wait for 20 us;
      for i in C_CART_COPY'range loop rom(i, C_CART_COPY(i)); end loop;
      for i in C_CART_CODE'range loop rom(16#20# + i, C_CART_CODE(i)); end loop;
      reset_core <= '0';
      cart_seen(false, "none loaded");
      cart_write(C_CSR, x"0001");
      for i in 0 to 479 loop                                                  -- bank 32 ROM, 33 RAM without data
         if i < C_CRT_START'length then
            cart_write(i, std_logic_vector(to_unsigned(character'pos(C_CRT_START(i + 1)), 16)));
         elsif i = 256 then cart_write(i, x"0001");
         elsif i = 257 then cart_write(i, x"0002");
         else               cart_write(i, x"0000");
         end if;
      end loop;
      for i in 0 to 16383 loop
         cart_write(480 + i, x"00" & cart_byte(i));
      end loop;
      -- Not one more or less. The first 16 bytes went there too, before the loader knew that it is a .crt
      cart_end(480 + 16384, 2);
      assert n_cart_loaded = 16 + 16384 report "cartridge: " & integer'image(n_cart_loaded) & " bytes in the SDRAM" severity failure;
      cart_read(C_CSR, word);
      assert word = x"0003" report "cartridge: status " & to_hstring(word) & " after a good file" severity failure;
      cart_seen(true, "loaded");

      -- CPU: also from the next X16 reset on. One line of the two is always on, as in the menu
      main_osm(C_MENU_CPU_65C816) <= '0';
      main_osm(C_MENU_CPU_65C02) <= '1';
      cart_seen(true, "65C02 chosen, no reset yet");
      reset_core <= '1';
      wait for 20 us;
      reset_core <= '0';
      cart_seen(true, "65C02", c02 => true);
      main_osm(C_MENU_CPU_65C02) <= '0';
      main_osm(C_MENU_CPU_65C816) <= '1';
      cart_seen(true, "65C816 chosen, no reset yet", c02 => true);
      reset_core <= '1';
      wait for 20 us;
      reset_core <= '0';
      cart_seen(true, "65C816 again");

      -- A wrong file: a C64 cartridge
      cart_write(C_CSR, x"0001");
      for i in 0 to 99 loop
         if i < C_C64_START'length then
            cart_write(i, std_logic_vector(to_unsigned(character'pos(C_C64_START(i + 1)), 16)));
         else
            cart_write(i, x"0000");
         end if;
      end loop;
      cart_end(100, 3);
      cart_read(C_CSR, word);
      assert word = x"0002" report "cartridge: status " & to_hstring(word) & " after a wrong file" severity failure;
      cart_read(C_CSR + 16#11#, word);
      assert word = x"0005" report "cartridge: error code " & to_hstring(word) severity failure;
      for i in 0 to C_C64_TEXT'length loop
         cart_read(C_CSR + 16#100# + i, word);
         if i = C_C64_TEXT'length then
            assert word = x"0000" report "cartridge: no end of the error text" severity failure;
         else
            assert to_integer(unsigned(word)) = character'pos(C_C64_TEXT(i + 1)) report "cartridge: error text" severity failure;
         end if;
      end loop;
      cart_seen(false, "wrong file");

      nv_check("at the end");
      main_done <= true;
      wait until mouse_checked;

      assert n_positive > 1000 and n_negative > 1000
         report "no tone: " & integer'image(n_positive) & " samples above, " & integer'image(n_negative) & " below zero"
         severity failure;
      report "tb_main: passed, " & integer'image(frames) & " frames, " & integer'image(colour_frames) & " with colours; tone: " &
         integer'image(n_positive) & " samples above, " & integer'image(n_negative) & " below zero";
      std.env.finish;
      wait;
   end process p_main;

   p_timeout : process
   begin
      wait for 300 ms;
      report "timeout" severity failure;
      wait;
   end process p_timeout;

end architecture sim;
