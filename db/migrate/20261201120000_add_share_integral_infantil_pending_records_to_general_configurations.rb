# frozen_string_literal: true

class AddShareIntegralInfantilPendingRecordsToGeneralConfigurations < ActiveRecord::Migration[5.0]
  def change
    add_column :general_configurations, :share_integral_infantil_pending_records, :boolean,
               null: false, default: false
  end
end