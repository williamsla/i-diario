require 'rails_helper'
require 'hexapdf'
require 'tempfile'

RSpec.describe DiaryCoverReport, type: :report do
  let(:png_data) do
    Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
  end

  def configuration_with_logo
    file = Tempfile.new(['logo', '.png'])
    file.binmode
    file.write(png_data)
    file.flush
    file.rewind

    config = create(:entity_configuration, entity_name: 'Prefeitura', organ_name: 'Educação')
    config.logo = file
    config.save!
    config
  ensure
    file.close!
  end

  it 'grava o brasão na primeira página depois de montar a capa' do
    entity_configuration = configuration_with_logo
    classroom = create(:classroom)
    teacher = create(:teacher)
    pdf = HexaPDF::Document.new

    described_class.build(
      pdf,
      entity_configuration,
      classroom.unity,
      classroom,
      '',
      teacher,
      classroom.year
    )

    output = Tempfile.new(['diary-cover', '.pdf'])
    output.binmode
    pdf.write(output.path, optimize: true)
    output.flush

    images = HexaPDF::Document.open(output.path).pages.first.resources[:XObject]
    expect(images).to be_present
    expect(images.each_value.any? { |obj| obj[:Subtype] == :Image }).to eq(true)
  ensure
    output.close! if output
  end
end
