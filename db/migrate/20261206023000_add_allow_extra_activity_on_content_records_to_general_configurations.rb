# frozen_string_literal: true

class AddAllowExtraActivityOnContentRecordsToGeneralConfigurations < ActiveRecord::Migration[5.0]
  def change
    add_column :general_configurations, :allow_extra_activity_on_content_records, :boolean,
               null: false, default: false
  end
end
