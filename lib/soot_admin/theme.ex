defmodule SootAdmin.Theme do
  @moduledoc """
  The Cinder theme of the admin tables: dense rows, a header that stays
  in view, filters in one row above the table and the page controls
  below it.

  A Cinder theme maps each part of a table to a class string. This one
  maps them to the `soot-*` classes of `priv/soot_admin.css`, the same
  stylesheet the rest of the admin pages use, so the tables are
  restyled in that one place. The sort arrows are drawn by that
  stylesheet too; no icon font is involved.

  Every `table/1` component of `soot_admin` uses it by default and
  takes `theme` to use another one (a built-in Cinder theme name or a
  module of your own):

      defmodule MyAppWeb.AdminTheme do
        use Cinder.Theme
        extends SootAdmin.Theme

        set :th_class, "my-header-cell"
      end

      <SootAdmin.DeviceTable.table actor={@current_user} theme={MyAppWeb.AdminTheme} />
  """

  use Cinder.Theme

  # Table
  set(:container_class, "soot-cinder")
  set(:controls_class, "")
  set(:table_wrapper_class, "soot-table-wrap")
  set(:table_class, "soot-table")
  set(:thead_class, "")
  set(:tbody_class, "")
  set(:header_row_class, "")
  set(:row_class, "")
  set(:th_class, "")
  set(:td_class, "")
  set(:empty_class, "soot-empty")
  set(:error_container_class, "soot-note soot-note-bad")
  set(:error_message_class, "")

  # Filters
  set(:filter_container_class, "soot-cinder-filters")
  set(:filter_header_class, "soot-cinder-filter-head")
  set(:filter_title_class, "")
  set(:filter_count_class, "soot-cinder-filter-count")
  set(:filter_clear_all_class, "soot-cinder-clear")
  set(:filter_inputs_class, "soot-cinder-inputs")
  set(:filter_input_wrapper_class, "soot-cinder-filter")
  set(:filter_label_class, "soot-label")
  set(:filter_clear_button_class, "soot-cinder-clear")
  set(:filter_text_input_class, "soot-input")
  set(:filter_date_input_class, "soot-input")
  set(:filter_number_input_class, "soot-input")
  set(:filter_select_input_class, "soot-select")
  set(:filter_select_container_class, "relative")
  set(:filter_select_dropdown_class, "soot-cinder-dropdown")
  set(:filter_select_option_class, "soot-cinder-option")
  set(:filter_select_label_class, "")
  set(:filter_select_empty_class, "soot-cinder-option soot-muted")
  set(:filter_select_arrow_class, "")
  set(:filter_select_placeholder_class, "soot-muted")
  set(:filter_multiselect_container_class, "relative")
  set(:filter_multiselect_dropdown_class, "soot-cinder-dropdown")
  set(:filter_multiselect_option_class, "soot-cinder-option")
  set(:filter_multiselect_empty_class, "soot-cinder-option soot-muted")
  set(:filter_range_separator_class, "soot-muted")

  # Pagination
  set(:pagination_wrapper_class, "soot-cinder-pages")
  set(:pagination_container_class, "soot-cinder-pages-row")
  set(:pagination_info_class, "")
  set(:pagination_count_class, "")
  set(:pagination_nav_class, "soot-cinder-nav")
  set(:pagination_button_class, "soot-cinder-page")
  set(:pagination_current_class, "soot-cinder-page-current")
  set(:page_size_container_class, "soot-cinder-size")
  set(:page_size_label_class, "")
  set(:page_size_dropdown_class, "soot-button")
  set(:page_size_dropdown_container_class, "soot-cinder-size-menu")
  set(:page_size_option_class, "soot-cinder-option")
  set(:page_size_selected_class, "soot-cinder-option-selected")

  # Sorting: arrows drawn in CSS
  set(:sort_indicator_class, "soot-cinder-sort")
  set(:sort_arrow_wrapper_class, "")
  set(:sort_asc_icon_name, "soot-sort-asc")
  set(:sort_asc_icon_class, "")
  set(:sort_desc_icon_name, "soot-sort-desc")
  set(:sort_desc_icon_class, "")
  set(:sort_none_icon_name, "soot-sort-none")
  set(:sort_none_icon_class, "")

  # Loading
  set(:loading_overlay_class, "soot-cinder-loading")
  set(:loading_container_class, "")
  set(:loading_spinner_class, "soot-cinder-spinner")
  set(:loading_spinner_circle_class, "")
  set(:loading_spinner_path_class, "")

  # Search
  set(:search_input_class, "soot-input")
  set(:search_icon_class, "soot-cinder-spinner")

  # Buttons
  set(:button_class, "soot-button")
  set(:button_primary_class, "soot-button-strong")
  set(:button_secondary_class, "")
  set(:button_danger_class, "soot-button-strong")
  set(:button_disabled_class, "")
end
