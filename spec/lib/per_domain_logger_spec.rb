# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe PerDomainLogger do
  around do |example|
    Dir.mktmpdir do |dir|
      @log_dir = dir
      example.run
    end
  end

  after { Entity.current = nil }

  it 'grava cada município no próprio arquivo quando as threads se intercalam' do
    logger = described_class.new(@log_dir)
    logger.level = Logger::INFO

    agua_branca = instance_double(Entity, domain: 'diario.aguabranca.ensino.site')
    caninde = instance_double(Entity, domain: 'diario.caninde.ensino.site')

    ready = Queue.new
    resume = Queue.new

    agua_branca_thread = Thread.new do
      Entity.current = agua_branca
      ready << true
      resume.pop
      logger.info('GET ieducar.aguabranca')
    end

    caninde_thread = Thread.new do
      Entity.current = caninde
      ready << true
      resume.pop
      logger.info('GET ieducar.caninde student-scores')
    end

    2.times { ready.pop }
    2.times { resume << true }
    [agua_branca_thread, caninde_thread].each(&:join)
    logger.close

    agua_branca_log = File.read(File.join(@log_dir, 'diario.aguabranca.ensino.site.log'))
    caninde_log = File.read(File.join(@log_dir, 'diario.caninde.ensino.site.log'))

    expect(agua_branca_log).to include('GET ieducar.aguabranca')
    expect(agua_branca_log).not_to include('ieducar.caninde')
    expect(caninde_log).to include('GET ieducar.caninde student-scores')
    expect(caninde_log).not_to include('ieducar.aguabranca')
  end
end
